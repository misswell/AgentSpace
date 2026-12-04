import Foundation

/// The two execution modes a Worker can use. The GUI mode is the existing
/// Aqua-session daemon. The headless mode serves the non-GUI part of the same
/// protocol from a system LaunchDaemon after a reboot.
public enum WorkerMode: String, Codable, Sendable {
    case nativeAqua
    case headless

    public var displayName: String {
        switch self {
        case .nativeAqua:
            return NSLocalizedString("Aqua desktop", comment: "")
        case .headless:
            return NSLocalizedString("Headless runtime", comment: "")
        }
    }
}

/// The user-visible session phases required by the native/headless backend
/// contract. These are derived facts and do not replace the persisted
/// `SpaceState` compatibility keys.
public enum AgentSessionPhase: String, Equatable, Sendable, CaseIterable {
    case noSession = "NO_SESSION"
    case headlessRunning = "HEADLESS_RUNNING"
    case guiSessionReady = "GUI_SESSION_READY"
    case workerStarting = "WORKER_STARTING"
    case workerReady = "WORKER_READY"
    case desktopLocked = "DESKTOP_LOCKED"
    case needsLogin = "NEEDS_LOGIN"
    case failed = "FAILED"
}

/// Pure derivation shared by the GUI, CLI and tests.
public enum AgentSessionState {
    public static func phase(
        workerOnline: Bool,
        backend: WorkerMode?,
        sessionVerdict: String?,
        desktopReady: Bool?,
        desktopLocked: Bool,
        graphicalSession: Bool?,
        hasProblem: Bool
    ) -> AgentSessionPhase {
        if hasProblem { return .failed }
        if workerOnline, backend == .headless { return .headlessRunning }
        if workerOnline {
            if sessionVerdict == .some("isConsole")
                || sessionVerdict == .some("indeterminate")
                || sessionVerdict == .some("noWindowServer") {
                return .failed
            }
            if desktopLocked { return .desktopLocked }
            if sessionVerdict == .some("usable"), desktopReady == true {
                return .workerReady
            }
            return .workerStarting
        }
        switch graphicalSession {
        case .some(true): return .guiSessionReady
        case .some(false): return .needsLogin
        case nil: return .noSession
        }
    }
}

/// Interprets an existing account's launchd GUI domain. This backend never
/// creates a login session, starts Screen Sharing, or changes the console user.
public enum NativeAquaBackend {
    public static func graphicalSessionAvailable(_ verdict: LaunchdDomain.Verdict) -> Bool? {
        switch verdict {
        case .graphical: return true
        case .absent: return false
        case .unusable: return nil
        }
    }
}

/// Which Worker lifecycle a start request should use. This is pure so the
/// privileged helper's decision is testable without root or a real account.
public enum WorkerStartDecision: Equatable, Sendable {
    case nativeAqua
    case headless
    case needsLogin

    public static func decide(
        allowHeadless: Bool,
        aqua: LaunchdDomain.Verdict
    ) -> WorkerStartDecision {
        switch aqua {
        case .graphical:
            return .nativeAqua
        case .absent where allowHeadless:
            return .headless
        case .absent:
            return .needsLogin
        case .unusable:
            // Unreadable is not evidence of absence. Preserve the existing path,
            // which lets launchd's own bootstrap answer or fail explicitly.
            return .nativeAqua
        }
    }
}
