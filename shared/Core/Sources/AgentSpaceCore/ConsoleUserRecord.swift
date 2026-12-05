import Foundation
import SystemConfiguration

/// macOS keeps one record of who is at the console — `State:/Users/ConsoleUser`
/// — and `loginwindow` rewrites its top-level identity at every login
/// (`-[Login1 doLogin]`, §415), whichever session is actually on the physical
/// display. A login that arrives through Screen Sharing therefore hands the
/// record to the agent account while the human's session stays on the console,
/// and nothing takes it back when the agent logs out.
///
/// Software that gates on the record then treats the human as switched out.
/// OpenVPN Connect watches exactly this key: it drops the human's tunnel the
/// moment the record names another uid and refuses to start one until the record
/// names the human again.
///
/// The record also carries, per session, the flag that says which session is on
/// the physical console. That flag is the truth this rule follows.
public enum ConsoleUserRecord {
    public static let storeKey = "State:/Users/ConsoleUser"

    public struct Correction: Equatable, Sendable {
        /// The account whose session is on the console, and so the only account
        /// a correction ever moves the record to.
        public let name: String
        public let uid: uid_t
        public let gid: gid_t
        /// What the record said before. Nil when it carried no uid.
        public let recordedUID: uid_t?
    }

    /// The identity `loginwindow` last wrote at the top level.
    public static func recordedUID(of record: [String: Any]) -> uid_t? {
        number(record["UID"])
    }

    public struct ConsoleSession: Equatable, Sendable {
        public let name: String
        public let uid: uid_t
        public let gid: gid_t
    }

    /// The one session the record itself puts on the console. Nil when none
    /// does, when that session has no account (the login window), or when more
    /// than one claims to be: none of those is a state to interpret.
    public static func consoleSession(of record: [String: Any]) -> ConsoleSession? {
        var found: ConsoleSession?
        for session in sessions(of: record) {
            guard isTrue(session["kCGSSessionOnConsoleKey"]),
                  let name = session["kCGSSessionUserNameKey"] as? String,
                  let uid = number(session["kCGSSessionUserIDKey"]),
                  let gid = number(session["kCGSSessionGroupIDKey"]) else { continue }
            guard found == nil else { return nil }
            found = ConsoleSession(name: name, uid: uid, gid: gid)
        }
        return found
    }

    /// The correction that puts the record back on `requesterUID`, or nil when
    /// there is none to make: the record already names that account, it names
    /// no account at all (the login window, which is a transition loginwindow
    /// owns and which the software watching the record already tolerates),
    /// that account's session is not the one on the console, or the record
    /// does not say who is. So a request can only ever move the record to the
    /// asking account, and only while that account is the one at the keyboard.
    public static func correction(of record: [String: Any], requesterUID: uid_t) -> Correction? {
        guard let onConsole = consoleSession(of: record), onConsole.uid == requesterUID,
              let recorded = recordedUID(of: record), recorded != requesterUID else { return nil }
        return Correction(name: onConsole.name, uid: onConsole.uid, gid: onConsole.gid, recordedUID: recorded)
    }

    /// The same record with its top-level identity replaced. This is what
    /// `SCDynamicStoreSetConsoleInformation` writes for `loginwindow`: a name, a
    /// uid, a gid and the session list. Every session entry is left exactly as
    /// it was.
    public static func applying(_ correction: Correction, to record: [String: Any]) -> [String: Any] {
        var corrected = record
        corrected["Name"] = correction.name
        // Bridged as numbers before they reach configd, which stores CF types.
        corrected["UID"] = Int(correction.uid)
        corrected["GID"] = Int(correction.gid)
        return corrected
    }

    /// The record as configd holds it now. One connection per call; a caller
    /// that reads on every tick holds a `Reader` instead.
    public static func current() -> [String: Any]? {
        Reader()?.record()
    }

    /// One connection to configd, for a caller that reads the record often.
    public final class Reader: @unchecked Sendable {
        private let store: SCDynamicStore?

        public init?() {
            guard let store = SCDynamicStoreCreate(nil, "AgentSpace.consoleUserRecord" as CFString, nil, nil) else {
                return nil
            }
            self.store = store
        }

        public func record() -> [String: Any]? {
            guard let store else { return nil }
            return SCDynamicStoreCopyValue(store, storeKey as CFString) as? [String: Any]
        }
    }

    private static func sessions(of record: [String: Any]) -> [[String: Any]] {
        guard let list = record["SessionInfo"] as? [Any] else { return [] }
        return list.compactMap { $0 as? [String: Any] }
    }

    /// configd holds the per-session flags as the numbers 0 and 1 — the live
    /// record read on 2026-12-05 shows `kCGSSessionOnConsoleKey = 1` — while a
    /// record built in Swift carries a boolean. Both answer.
    private static func isTrue(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let number = value as? NSNumber { return number.boolValue }
        return (value as? Bool) == true
    }

    /// configd stores uid and gid as numbers. OpenVPN's log shows it also
    /// accepts a string, so the rule does too. A boolean is an `NSNumber` as
    /// well and is never an id.
    private static func number(_ value: Any?) -> UInt32? {
        guard let value else { return nil }
        switch value {
        case let number as NSNumber:
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.uint32Value
        case let string as String:
            return UInt32(string)
        default:
            return nil
        }
    }
}
