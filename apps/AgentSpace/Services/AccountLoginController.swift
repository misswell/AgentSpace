import AppKit
import AgentSpaceCore
import os

/// The sheet's own log line. Measured on 2026-10-09: a sign-in that had actually
/// succeeded sat on 「正在等待 Agent 桌面…」 for minutes it could not explain, and nothing outside
/// this process could say which of four conditions it was waiting on.
private let loginLog = Logger(subsystem: BundleIdentifiers.logSubsystem, category: "login")

@MainActor
final class AccountLoginController: ObservableObject {
    enum Phase: Equatable {
        case idle, starting, sharingDisabled, waiting, finishing, connected, failed(String)
    }
    @Published private(set) var phase: Phase = .idle
    /// Why `phase == .waiting`. Set by the same poll that decides it, and only
    /// logged when it changes.
    @Published private(set) var wait: AccountLogin.Wait?
    /// True while the sheet is showing one of the failures whose fix is the
    /// helper swap. The sheet draws 「重新安装助手…」 for exactly this state, so a
    /// message that used to send the person to another window ends in the
    /// button that does the work.
    @Published private(set) var needsHelperRepair = false
    @Published private(set) var isRepairingHelper = false
    private var task: Task<Void, Never>?
    private var relay: ScreenSharingRelay?
    @Published private(set) var usedScreenSharing = false
    private weak var model: AppModel?
    private let account: AgentAccount

    private static let screenSharingBundleID = "com.apple.ScreenSharing"

    init(account: AgentAccount, model: AppModel) {
        self.account = account
        self.model = model
    }

    /// One edge per reason, so a wait that lasts ten minutes is one log line
    /// rather than two hundred. `.log` and not `.info`, because the line a reader
    /// is sent to look for must arrive: on the owner's Mac the `sign-in gave up
    /// after 10 minutes …` error from this very sheet is in the log (08:43:11 on
    /// 2026-10-10) while the info-level reason line from the same process, same
    /// subsystem and same category is not there at all — not even with
    /// `log show --info`, which does show this subsystem's info lines from the
    /// root helper. Default level is the one both the Worker and the helper prove
    /// reaches the log here.
    private func setWait(_ next: AccountLogin.Wait?, detail: String? = nil) {
        guard wait != next else { return }
        wait = next
        if let next {
            let suffix = detail.map { " — \($0)" } ?? ""
            loginLog.log("sign-in is still waiting: \(next.logLabel, privacy: .public)\(suffix, privacy: .public)")
        } else {
            loginLog.log("sign-in is complete: the agent desktop is ready")
        }
    }

    /// The wait's own clock: how long it has sat in *one* state, rather than how
    /// long it is since the click. Timed from the click, 600 seconds can expire
    /// while a person is still at the macOS window — the measured case stayed
    /// locked for 5 m 12 s after its Worker came online — and a login that was
    /// succeeding gets reported as one that failed. Timed per state, ten minutes
    /// of the same unanswered condition is a real failure and says so.
    ///
    /// One state is exempt, because only a person can end it: the lock screen.
    /// How long they take is not this product's to time out. Every other state is
    /// AgentSpace's own work, and a wait on it must end rather than spin forever.
    private var watched: AccountLogin.Wait?
    private var sinceChange = Date()

    private func note(_ next: AccountLogin.Wait?, detail: String? = nil) {
        if next != watched { watched = next; sinceChange = Date() }
        setWait(next, detail: detail)
    }

    private func stalled() -> Bool {
        guard let watched, !watched.waitsOnAPerson else { return false }
        return Date().timeIntervalSince(sinceChange) > 600
    }

    /// Giving up on AgentSpace's own work is rare enough to be worth a line: the
    /// person sees the same timeout either way, but only the log says which
    /// condition never cleared.
    private func fail(_ message: String, stalledOn wait: AccountLogin.Wait) {
        loginLog.error("sign-in gave up after 10 minutes in one state: \(wait.logLabel, privacy: .public)")
        self.fail(message)
    }

    func start() { start(screenSharing: false) }

    func startScreenSharing() { start(screenSharing: true) }

    private nonisolated static func inspectSession(for account: AgentAccount) async -> AccountLogin.SessionProbe {
        await Task.detached(priority: .utility) {
            let request = HelperRequest(operation: .sessionInfo, spaceID: account.id,
                username: account.username, mainUser: NSUserName(),
                runtimeRoot: account.runtimeRoot ?? RuntimePaths.root, uid: account.uid)
            do {
                return AccountLogin.probe(try HelperClient.call(request, timeout: 5), for: account)
            } catch {
                return .unusable(detail: "\(error)")
            }
        }.value
    }

    private func start(screenSharing: Bool) {
        guard task == nil, !isRepairingHelper else { return }
        usedScreenSharing = screenSharing
        watched = nil
        sinceChange = Date()
        needsHelperRepair = false
        phase = .starting
        task = Task { [weak self] in
            guard let self else { return }
            // Re-read both the registry and Directory Service at the action,
            // rather than trusting a stale selected row or a hand-crafted URL.
            let eligible = await Task.detached(priority: .userInitiated) {
                let registry = SpaceService().loadRegistry()
                return registry.spaces.contains { $0.id == self.account.id && $0.uid == self.account.uid && $0.username == self.account.username }
                    && AccountLogin.permits(self.account, candidates: AccountDiscovery.discover())
            }.value
            guard !Task.isCancelled else { return }
            guard eligible else {
                self.fail(NSLocalizedString("This account is no longer an attached standard user. Refresh the account list.", comment: "")); return
            }
            // An in-app update replaces only /Applications/AgentSpace.app, so the
            // daemon that answers the next question can still be the one the
            // previous release installed — and a fix that lives in the helper is
            // not in the running one. It is named as stale *before* it is asked
            // anything (§411): on 2026-12-04 a helper from the previous release
            // answered a signed-out account with the pre-§411 "uninspectable",
            // and the sheet sent the owner to reinstall it five times without
            // once saying the account was signed out. A stale helper gets the one
            // message that is true of it; only a current one's answers are read
            // as the account's state.
            if let model = self.model {
                await model.recheckHelper()
                guard !Task.isCancelled else { return }
                if model.helperState.isStaleBinary {
                    self.needsHelperRepair = true
                    self.fail(NSLocalizedString("The installed helper is from an earlier version of AgentSpace. Reinstall it below and allow the administrator approval, then try again.", comment: ""))
                    return
                }
            }
            let initialSession = await Self.inspectSession(for: self.account)
            guard !Task.isCancelled else { return }
            if case .unusable(let detail) = initialSession {
                loginLog.error("could not inspect the agent session: \(detail, privacy: .public)")
                self.needsHelperRepair = true
                self.fail(NSLocalizedString("The privileged helper could not inspect this account. Reinstall it below, then try again.", comment: "")); return
            }
            if !screenSharing {
                let account = self.account
                guard initialSession == .graphicalSession else {
                    self.fail(NSLocalizedString("Sign in to the agent account using macOS, switch back to your main account, then try again.", comment: "")); return
                }
                guard let model = self.model else { self.task = nil; return }
                self.phase = .finishing
                for _ in 0..<20 {
                    let outcome = await model.prepareAccountAfterLogin(account)
                    guard !Task.isCancelled else { return }
                    switch outcome {
                    case .connected:
                        self.phase = .connected
                        self.task = nil
                        return
                    case .failed(let error): self.fail(error); return
                    case .waiting(.desktopLocked):
                        self.fail(NSLocalizedString("Sign in to the agent account using macOS, switch back to your main account, then try again.", comment: "")); return
                    case .waiting: break
                    }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { return }
                }
                self.fail(NSLocalizedString("The agent desktop is not ready yet. Sign in using macOS, switch back to your main account, then try again.", comment: ""))
                return
            }
            guard await ScreenSharingRelay.isAvailable() else {
                if !Task.isCancelled { self.phase = .sharingDisabled; self.task = nil }
                return
            }
            guard !Task.isCancelled else { return }
            let relay = ScreenSharingRelay()
            self.relay = relay
            do {
                let stablePort = ScreenSharingRelay.stablePort(for: self.account.id)
                let port = try await relay.start(preferredPort: stablePort)
                if port != stablePort {
                    loginLog.log("sign-in relay fell back to port \(port, privacy: .public), not the account's \(stablePort, privacy: .public): another local process held it, so macOS cannot find the remembered password this time")
                }
                guard !Task.isCancelled else { return }
                guard let url = AccountLogin.url(username: self.account.username, port: port),
                      let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.screenSharingBundleID) else {
                    self.fail(NSLocalizedString("The macOS Screen Sharing app could not be found.", comment: "")); return
                }
                let beforeLogin = await Task.detached(priority: .utility) {
                    SystemCompatibilityMonitor.capture()
                }.value
                guard !Task.isCancelled else { return }
                let opened: Bool = await withCheckedContinuation { continuation in
                    let configuration = NSWorkspace.OpenConfiguration()
                    NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration) { application, error in
                        continuation.resume(returning: application != nil && error == nil)
                    }
                }
                guard !Task.isCancelled else { return }
                guard opened else {
                    self.fail(NSLocalizedString("The macOS sign-in window could not be opened. Try again.", comment: "")); return
                }
                self.phase = .waiting
                var measuredGraphicalSession = false
                while !Task.isCancelled {
                    let account = self.account
                    // A GUI domain, not 'any process with this uid'. SSH and a
                    // stopped worker cannot masquerade as a successful desktop login.
                    // The answer is kept as three outcomes rather than collapsed
                    // to a boolean: `try?` here is what let a broken probe report
                    // a granted login as one that never happened.
                    let probe = await Self.inspectSession(for: account)
                    guard !Task.isCancelled else { return }
                    switch probe {
                    case .unusable(let detail):
                        note(.probeFailed, detail: detail)
                        guard !stalled() else {
                            self.needsHelperRepair = true
                            self.fail(NSLocalizedString("AgentSpace could not confirm the agent account's desktop session. Reinstall the helper below, then try again.", comment: ""), stalledOn: .probeFailed)
                            return
                        }
                    case .noSession:
                        note(.noSession)
                        guard !stalled() else {
                            self.fail(NSLocalizedString("Sign-in timed out. Close the temporary Screen Sharing window and try again.", comment: ""), stalledOn: .noSession)
                            return
                        }
                    case .graphicalSession:
                        if let model = self.model {
                            if !measuredGraphicalSession {
                                measuredGraphicalSession = true
                                let afterLogin = await Task.detached(priority: .utility) {
                                    SystemCompatibilityMonitor.capture()
                                }.value
                                guard !Task.isCancelled else { return }
                                model.systemCompatibilityReport = (
                                    account.displayName, Date(), .init(before: beforeLogin, after: afterLogin))
                            }
                            self.phase = .finishing
                            let outcome = await model.prepareAccountAfterLogin(account)
                            guard !Task.isCancelled else { return }
                            switch outcome {
                            case .failed(let error): self.fail(error); return
                            case .waiting(let reason):
                                self.phase = .waiting
                                note(reason)
                                guard !stalled() else {
                                    self.fail(NSLocalizedString("Sign-in timed out. Close the temporary Screen Sharing window and try again.", comment: ""), stalledOn: reason)
                                    return
                                }
                            case .connected:
                                self.phase = .connected
                                note(nil)
                                self.task = nil
                                return
                            }
                        }
                    }
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                }
            } catch {
                if !Task.isCancelled {
                    self.fail(NSLocalizedString("The local sign-in connection could not be started. Try again.", comment: ""))
                }
            }
        }
    }

    /// Repair the helper from inside the sheet.
    ///
    /// This is the same awaited swap 「重新安装助手…」 runs elsewhere, including
    /// macOS's single administrator approval. When it returns ready, the sign-in
    /// that was blocked resumes by itself; when it does not, `helperFailure`
    /// carries the refusal where this sheet can show it (§269: no alert presents
    /// over a sheet).
    func repairHelper() {
        guard let model, !isRepairingHelper, !model.isInstallingHelper else { return }
        isRepairingHelper = true
        Task { [weak self] in
            let repaired = await model.reinstallHelperNow(alertOnFailure: false)
            guard let self else { return }
            self.isRepairingHelper = false
            guard repaired else { return }
            self.needsHelperRepair = false
            self.start(screenSharing: self.usedScreenSharing)
        }
    }

    func stop(preserveConnection: Bool = false) {
        task?.cancel()
        task = nil
        if preserveConnection && phase == .connected {
            relay?.finishWhenConnectionCloses()
        } else {
            relay?.stop()
        }
        relay = nil
    }

    private func fail(_ message: String) {
        stop()
        phase = .failed(message)
    }
}
