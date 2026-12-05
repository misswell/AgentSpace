import AppKit
import AgentSpaceCore
import os

private let loginLog = Logger(subsystem: BundleIdentifiers.logSubsystem, category: "login")

/// All desktop entry points attach to a verified session. An external login
/// client can create a new session even if a previous probe saw an existing one.
@MainActor
final class AccountLoginController: ObservableObject {
    enum Resolution: Equatable {
        /// The session exists but has no display: the virtual display belonged to
        /// the Screen Sharing window and left with it (§416).
        case connected, needsLogin, locked, noDisplay, repair(String), failed(String), cancelled

        var message: String {
            switch self {
            case .needsLogin:
                return NSLocalizedString("This account has no desktop session. Start Agent can run commands without signing in. A desktop requires an existing macOS login. A new login can interrupt VPNs and other apps.", comment: "")
            case .locked:
                return NSLocalizedString("This desktop is locked. Unlock the agent account in macOS, then check again. Background commands do not require an unlocked desktop.", comment: "")
            case .noDisplay:
                return NSLocalizedString("This account's desktop has no display right now, so there is nothing to show. Open Desktop again: Apple's Screen Sharing window reconnects without a new login and gives the desktop one.", comment: "")
            case .repair(let message), .failed(let message): return message
            case .connected, .cancelled: return ""
            }
        }

        var code: String {
            switch self {
            case .needsLogin: return AgentSessionPhase.needsLogin.rawValue
            case .locked: return AgentSessionPhase.desktopLocked.rawValue
            case .noDisplay: return "NO_DISPLAY"
            case .repair: return "HELPER_UNAVAILABLE"
            case .failed: return "SESSION_NOT_READY"
            case .connected: return AgentSessionPhase.workerReady.rawValue
            case .cancelled: return "CANCELLED"
            }
        }
    }

    /// The explicit sign-in path still belongs to Apple's Screen Sharing
    /// client. AgentSpace starts the loopback transport and waits for a verified
    /// UID/desktop, but never receives the password and never selects the
    /// controller account as a fallback.
    enum ScreenSharingPhase: Equatable {
        case idle, starting, sharingDisabled, waiting(AccountLogin.Wait?), finishing
        case connected, failed(String)
    }

    @Published private(set) var result: Resolution?
    @Published private(set) var screenSharingPhase: ScreenSharingPhase = .idle
    @Published private(set) var wait: AccountLogin.Wait?
    @Published private(set) var usedScreenSharing = false
    @Published private(set) var isBusy = false
    @Published private(set) var isRepairingHelper = false
    private var task: Task<Void, Never>?
    private var relay: ScreenSharingRelay?
    private var watched: AccountLogin.Wait?
    private var sinceChange = Date()
    private var systemClientOpenedAt: Date?
    private static let systemClientAttachGrace: TimeInterval = 5
    /// The physical display's mode, captured before Apple's window opens and put
    /// back when the sign-in ends (§417).
    private var physicalDisplay: MainDisplayModeSnapshot?
    private var screenSharingConnected: (() -> Void)?
    private var screenSharingFailed: ((String) -> Void)?
    private var screenSharingClosed: (() -> Void)?
    private weak var model: AppModel?
    private let account: AgentAccount
    private static let screenSharingBundleID = "com.apple.ScreenSharing"

    var needsHelperRepair: Bool {
        if case .repair = result { return true }
        return false
    }

    var canStartScreenSharing: Bool {
        guard result != .connected, screenSharingPhase != .starting,
              screenSharingPhase != .finishing, screenSharingPhase != .connected else {
            return false
        }
        return true
    }

    init(account: AgentAccount, model: AppModel) {
        self.account = account
        self.model = model
    }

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

    private nonisolated static func isEligible(_ account: AgentAccount) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            SpaceService().loadRegistry().spaces.contains {
                $0.id == account.id && $0.uid == account.uid && $0.username == account.username
                    && $0.runtimeRoot == account.runtimeRoot
            } && AccountLogin.permits(account, candidates: AccountDiscovery.discover())
        }.value
    }

    static func resolve(account: AgentAccount, model: AppModel) async -> Resolution {
        let eligible = await isEligible(account)
        guard eligible else {
            return .failed(NSLocalizedString("This account is no longer an attached standard user. Refresh the account list.", comment: ""))
        }
        await model.recheckHelper()
        guard !Task.isCancelled else { return .cancelled }
        if model.helperState.isStaleBinary {
            return .repair(NSLocalizedString("The installed helper is from an earlier version of AgentSpace. Reinstall it below and allow the administrator approval, then try again.", comment: ""))
        }
        let before = await Task.detached(priority: .utility) { SystemCompatibilityMonitor.capture() }.value
        let result = await checkExisting(
            inspect: { await inspectSession(for: account) },
            prepare: { mayStart in await model.prepareAccountAfterLogin(account, mayStart: mayStart) })
        let after = await Task.detached(priority: .utility) { SystemCompatibilityMonitor.capture() }.value
        model.systemCompatibilityReport = (account.displayName, Date(), .init(before: before, after: after))
        loginLog.log("existing desktop request: \(result.code, privacy: .public)")
        return Task.isCancelled ? .cancelled : result
    }

    /// The probe is fresh, never the sidebar cache or a process count. Check
    /// again after preparation because the account may log out during startup.
    /// A missing session never installs, stops, or restarts a background Worker.
    static func checkExisting(
        inspect: () async -> AccountLogin.SessionProbe,
        prepare: (Bool) async -> AppModel.AccountLoginPreparation,
        retry: () async -> Void = { try? await Task.sleep(nanoseconds: 1_000_000_000) }
    ) async -> Resolution {
        func refusal(_ probe: AccountLogin.SessionProbe) -> Resolution? {
            switch probe {
            case .graphicalSession: return nil
            case .noSession: return .needsLogin
            case .unusable(let detail):
                loginLog.error("could not inspect the agent session: \(detail, privacy: .public)")
                return .repair(NSLocalizedString("The privileged helper could not inspect this account. Reinstall it below, then try again.", comment: ""))
            }
        }
        for attempt in 0..<30 {
            if let denied = refusal(await inspect()) { return denied }
            guard !Task.isCancelled else { return .cancelled }
            let outcome = await prepare(attempt == 0)
            guard !Task.isCancelled else { return .cancelled }
            switch outcome {
            case .waiting(.noSession): return .needsLogin
            case .waiting(.desktopLocked): return .locked
            case .noDisplay: return .noDisplay
            case .waiting: await retry()
            case .connected: return refusal(await inspect()) ?? .connected
            case .failed(let message): return refusal(await inspect()) ?? .failed(message)
            }
        }
        return .failed(NSLocalizedString("The existing desktop is still starting. Check again shortly.", comment: ""))
    }

    func start() {
        guard !isBusy, let model else { return }
        screenSharingPhase = .idle
        isBusy = true
        result = nil
        task = Task { [weak self, account] in
            let outcome = await DesktopViewerWindowManager.shared.openChecked(for: account, model: model)
            guard !Task.isCancelled, let self else { return }
            self.result = outcome
            self.isBusy = false
            self.task = nil
        }
    }

    /// Explicitly create or reopen the agent's native Aqua session through
    /// Apple's client. The URL asks macOS 14+ for a high-performance virtual
    /// display. On this Mac that path attached to an existing background Aqua
    /// session with `wantConsole=0` and kept the main account's per-session
    /// console flag. VPN connectivity was disconnected during that observation,
    /// so it remains a separate acceptance claim. If the OS cannot provide the
    /// virtual-display path, Apple's client owns the fallback and AgentSpace
    /// still refuses to use the main account as the agent desktop.
    func startScreenSharing(
        onConnected: (() -> Void)? = nil,
        onFailure: ((String) -> Void)? = nil,
        onClosed: (() -> Void)? = nil
    ) {
        guard !isBusy, !isRepairingHelper, let model else { return }
        screenSharingConnected = onConnected
        screenSharingFailed = onFailure
        screenSharingClosed = onClosed
        usedScreenSharing = true
        watched = nil
        sinceChange = Date()
        result = nil
        wait = nil
        screenSharingPhase = .starting
        isBusy = true
        task = Task { [weak self, account] in
            guard let self else { return }
            guard await Self.isEligible(account) else {
                self.fail(NSLocalizedString("This account is no longer an attached standard user. Refresh the account list.", comment: ""))
                return
            }
            await model.recheckHelper()
            guard !Task.isCancelled else { return }
            if model.helperState.isStaleBinary {
                self.failRepair(NSLocalizedString("The installed helper is from an earlier version of AgentSpace. Reinstall it below and allow the administrator approval, then try again.", comment: ""))
                return
            }
            let initialSession = await Self.inspectSession(for: account)
            guard !Task.isCancelled else { return }
            if case .unusable(let detail) = initialSession {
                loginLog.error("could not inspect the agent session: \(detail, privacy: .public)")
                self.failRepair(NSLocalizedString("The privileged helper could not inspect this account. Reinstall it below, then try again.", comment: ""))
                return
            }
            guard await ScreenSharingRelay.isAvailable() else {
                let message = NSLocalizedString("Enable Screen Sharing in System Settings → General → Sharing. Choose Only these users and add the agent account, then try again.", comment: "")
                self.screenSharingPhase = .sharingDisabled
                self.isBusy = false
                self.task = nil
                self.relay?.stop()
                self.relay = nil
                self.notifyScreenSharingFailure(message)
                return
            }
            guard !Task.isCancelled else { return }
            let relay = ScreenSharingRelay()
            self.relay = relay
            do {
                let stablePort = ScreenSharingRelay.stablePort(for: account.id)
                let port = try await relay.start(preferredPort: stablePort)
                if port != stablePort {
                    loginLog.log("virtual-desktop relay fell back to port \(port, privacy: .public), not the account's \(stablePort, privacy: .public): another local process held the remembered-password port")
                }
                guard !Task.isCancelled else { return }
                guard let url = AccountLogin.url(username: account.username, port: port, virtualDisplay: true),
                      let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.screenSharingBundleID) else {
                    self.fail(NSLocalizedString("The macOS Screen Sharing app could not be found.", comment: ""))
                    return
                }
                // §417: the display configuration Apple's virtual display
                // performs rewrites the physical panel's own mode. Hold what the
                // person is looking at now; it is put back when this ends.
                self.physicalDisplay = MainDisplayModeSnapshot.capture()
                let beforeLogin = await Task.detached(priority: .utility) {
                    SystemCompatibilityMonitor.capture()
                }.value
                guard !Task.isCancelled else { return }
                let opened: Bool = await withCheckedContinuation { continuation in
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration) { application, error in
                        continuation.resume(returning: application != nil && error == nil)
                    }
                }
                guard !Task.isCancelled else { return }
                guard opened else {
                    self.fail(NSLocalizedString("The macOS sign-in window could not be opened. Try again.", comment: ""))
                    return
                }
                self.systemClientOpenedAt = Date()
                // Only a missing session is a wait. With a session already there
                // the phase stays `.starting` until the first probe says what is.
                self.note(initialSession == .noSession ? .noSession : nil)

                var measuredGraphicalSession = false
                var attemptedWorkerStart = false
                while !Task.isCancelled {
                    let probe = await Self.inspectSession(for: account)
                    guard !Task.isCancelled else { return }
                    switch probe {
                    case .unusable(let detail):
                        self.note(.probeFailed, detail: detail)
                        guard !self.stalled() else {
                            self.failRepair(NSLocalizedString("AgentSpace could not confirm the agent account's desktop session. Reinstall the helper below, then try again.", comment: ""))
                            return
                        }
                    case .noSession:
                        self.note(.noSession)
                        guard !self.stalled() else {
                            self.fail(NSLocalizedString("Sign-in timed out. Close the temporary Screen Sharing window and try again.", comment: ""))
                            return
                        }
                    case .graphicalSession:
                        if !measuredGraphicalSession {
                            measuredGraphicalSession = true
                            let afterLogin = await Task.detached(priority: .utility) {
                                SystemCompatibilityMonitor.capture()
                            }.value
                            guard !Task.isCancelled else { return }
                            model.systemCompatibilityReport = (
                                account.displayName, Date(), .init(before: beforeLogin, after: afterLogin))
                        }
                        self.screenSharingPhase = .finishing
                        let outcome = await model.prepareAccountAfterLogin(account, mayStart: !attemptedWorkerStart)
                        attemptedWorkerStart = true
                        guard !Task.isCancelled else { return }
                        switch outcome {
                        case .connected:
                            self.restorePhysicalDisplay()
                            self.note(nil)
                            self.result = .connected
                            self.screenSharingPhase = .connected
                            self.isBusy = false
                            self.task = nil
                            let connected = self.screenSharingConnected
                            self.screenSharingConnected = nil
                            self.screenSharingFailed = nil
                            self.relay?.finishWhenConnectionCloses(onClosed: { [weak self] in
                                Task { @MainActor [weak self] in
                                    guard let self else { return }
                                    let closed = self.screenSharingClosed
                                    self.screenSharingClosed = nil
                                    closed?()
                                }
                            })
                            connected?()
                            return
                        case .waiting(let reason):
                            self.screenSharingPhase = .waiting(reason)
                            self.note(reason)
                            guard !self.stalled() else {
                                self.fail(NSLocalizedString("Sign-in timed out. Close the temporary Screen Sharing window and try again.", comment: ""))
                                return
                            }
                        case .noDisplay:
                            // The system window is open but the session it
                            // opened has no display yet; keep waiting, bounded,
                            // exactly like a desktop that is still starting.
                            self.note(.desktopNotReady)
                            guard !self.stalled() else {
                                self.fail(NSLocalizedString("Sign-in timed out. Close the temporary Screen Sharing window and try again.", comment: ""))
                                return
                            }
                        case .failed(let message):
                            self.fail(message)
                            return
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

    func repairHelper() {
        guard let model, !isRepairingHelper, !model.isInstallingHelper else { return }
        isRepairingHelper = true
        task = Task { [weak self] in
            let repaired = await model.reinstallHelperNow(alertOnFailure: false)
            guard !Task.isCancelled, let self else { return }
            self.isRepairingHelper = false
            guard repaired else { return }
            if self.usedScreenSharing {
                self.startScreenSharing()
            } else {
                self.start()
            }
        }
    }

    func stop(preserveConnection: Bool = false) {
        restorePhysicalDisplay()
        task?.cancel()
        task = nil
        isBusy = false
        isRepairingHelper = false
        if preserveConnection && screenSharingPhase == .connected {
            relay?.finishWhenConnectionCloses()
        } else {
            relay?.stop()
        }
        relay = nil
    }

    /// True while this attempt is waiting for a person who no longer has the
    /// system window to answer in. A retained controller used to answer the
    /// next Open Desktop click with nothing until its loop gave up — ten
    /// minutes of `.noSession`, and never for a locked desktop — whenever the
    /// window was closed before the account signed in (§414).
    var systemClientAbandoned: Bool {
        guard wait != nil, let relay, let opened = systemClientOpenedAt else { return false }
        // The client needs a moment to launch and attach. A click inside it
        // repeats the one that just opened the window.
        guard Date().timeIntervalSince(opened) > Self.systemClientAttachGrace else { return false }
        return !relay.isForwarding
    }

    private func setWait(_ next: AccountLogin.Wait?, detail: String? = nil) {
        guard wait != next else { return }
        wait = next
        if let next {
            let suffix = detail.map { " — \($0)" } ?? ""
            loginLog.log("virtual desktop is still waiting: \(next.logLabel, privacy: .public)\(suffix, privacy: .public)")
        } else {
            loginLog.log("virtual desktop is ready")
        }
    }

    /// One edge per reason, so a wait that lasts ten minutes is one log line
    /// rather than two hundred. A reason moves the phase to waiting; the end of
    /// a wait moves nothing, because the caller says what came instead. Writing
    /// `.finishing` for a nil wait overwrote the success that had just been
    /// recorded: the sign-in panel went on reading 「Preparing the agent
    /// worker…」, its Open Desktop button never appeared, and closing it stopped
    /// the relay instead of preserving the connection (§414).
    private func note(_ next: AccountLogin.Wait?, detail: String? = nil) {
        if next != watched {
            watched = next
            sinceChange = Date()
        }
        setWait(next, detail: detail)
        if let next {
            screenSharingPhase = .waiting(next)
        }
    }

    private func stalled() -> Bool {
        guard let watched else { return false }
        if watched == .desktopLocked { return false }
        return Date().timeIntervalSince(sinceChange) > 600
    }

    /// §417: put the panel back the way the person had it. Called when the
    /// sign-in succeeds, fails or is stopped; a display already showing that
    /// mode costs nothing.
    private func restorePhysicalDisplay() {
        guard let snapshot = physicalDisplay else { return }
        physicalDisplay = nil
        guard !snapshot.isStillCurrent else { return }
        let restored = snapshot.restore()
        let now = CGDisplayCopyDisplayMode(snapshot.displayID).map { "\($0.width)x\($0.height)" } ?? "unknown"
        loginLog.log("physical display \(restored ? "restored" : "NOT restored") to \(snapshot.signature.width)x\(snapshot.signature.height) (now \(now, privacy: .public))")
    }

    private func fail(_ message: String) {
        restorePhysicalDisplay()
        stop()
        result = .failed(message)
        screenSharingPhase = .failed(message)
        notifyScreenSharingFailure(message)
    }

    private func failRepair(_ message: String) {
        restorePhysicalDisplay()
        stop()
        result = .repair(message)
        screenSharingPhase = .failed(message)
        notifyScreenSharingFailure(message)
    }

    private func notifyScreenSharingFailure(_ message: String) {
        let failed = screenSharingFailed
        screenSharingConnected = nil
        screenSharingFailed = nil
        screenSharingClosed = nil
        failed?(message)
    }
}
