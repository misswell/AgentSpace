import AppKit
import AgentSpaceCore
import os

private let loginLog = Logger(subsystem: BundleIdentifiers.logSubsystem, category: "login")

/// All desktop entry points attach to a verified session. An external login
/// client can create a new session even if a previous probe saw an existing one.
@MainActor
final class AccountLoginController: ObservableObject {
    enum Resolution: Equatable {
        case connected, needsLogin, locked, repair(String), failed(String), cancelled

        var message: String {
            switch self {
            case .needsLogin:
                return NSLocalizedString("This account has no desktop session. Start Agent can run commands without signing in. A desktop requires an existing macOS login. A new login can interrupt VPNs and other apps.", comment: "")
            case .locked:
                return NSLocalizedString("This desktop is locked. Unlock the agent account in macOS, then check again. Background commands do not require an unlocked desktop.", comment: "")
            case .repair(let message), .failed(let message): return message
            case .connected, .cancelled: return ""
            }
        }

        var code: String {
            switch self {
            case .needsLogin: return AgentSessionPhase.needsLogin.rawValue
            case .locked: return AgentSessionPhase.desktopLocked.rawValue
            case .repair: return "HELPER_UNAVAILABLE"
            case .failed: return "SESSION_NOT_READY"
            case .connected: return AgentSessionPhase.workerReady.rawValue
            case .cancelled: return "CANCELLED"
            }
        }
    }

    @Published private(set) var result: Resolution?
    @Published private(set) var isBusy = false
    @Published private(set) var isRepairingHelper = false
    private var task: Task<Void, Never>?
    private weak var model: AppModel?
    private let account: AgentAccount

    var needsHelperRepair: Bool {
        if case .repair = result { return true }
        return false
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

    static func resolve(account: AgentAccount, model: AppModel) async -> Resolution {
        let eligible = await Task.detached(priority: .userInitiated) {
            SpaceService().loadRegistry().spaces.contains {
                $0.id == account.id && $0.uid == account.uid && $0.username == account.username
                    && $0.runtimeRoot == account.runtimeRoot
            } && AccountLogin.permits(account, candidates: AccountDiscovery.discover())
        }.value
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
            case .waiting: await retry()
            case .connected: return refusal(await inspect()) ?? .connected
            case .failed(let message): return refusal(await inspect()) ?? .failed(message)
            }
        }
        return .failed(NSLocalizedString("The existing desktop is still starting. Check again shortly.", comment: ""))
    }

    func start() {
        guard !isBusy, let model else { return }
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

    func repairHelper() {
        guard let model, !isRepairingHelper, !model.isInstallingHelper else { return }
        isRepairingHelper = true
        task = Task { [weak self] in
            let repaired = await model.reinstallHelperNow(alertOnFailure: false)
            guard !Task.isCancelled, let self else { return }
            self.isRepairingHelper = false
            guard repaired else { return }
            self.start()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isBusy = false
        isRepairingHelper = false
    }
}
