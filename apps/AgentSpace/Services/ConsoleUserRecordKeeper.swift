import Foundation
import AgentSpaceCore
import os

private let consoleUserLog = Logger(subsystem: BundleIdentifiers.logSubsystem, category: "console-user")

/// §415: macOS hands its console-user record to whichever account logged in
/// last, so an agent login leaves the human's account recorded as switched out
/// while it is still the one at the keyboard. That record is what OpenVPN
/// Connect watches: it drops the human's tunnel and refuses to start one until
/// the record names the human again.
///
/// The record is read on every status tick — one configd read, no helper call —
/// and put right through the typed helper operation when it names another
/// account while the human's session is the one on the console. This corrects
/// the moment an agent login completes, and the state an earlier logout left
/// behind, without a restart or a user switch.
struct ConsoleUserRecordKeeper {
    enum Outcome: Equatable {
        /// The record named another account and now names the human's.
        case restored(from: uid_t?)
        /// The record and the console already agree.
        case consistent
        /// macOS refuses to let anyone but its own components write the record
        /// (`kSCStatusAccessError`). Asking again cannot change that.
        case forbidden(String)
        /// The helper answered and did not write. The record still differs.
        case refused(String)
        /// Nobody to ask: no helper, one that cannot be reached, or one from an
        /// earlier build that does not know the operation.
        case unavailable(String)
    }

    /// The record as read on a tick. Off the main actor: configd is a round trip.
    static func correction(_ reader: ConsoleUserRecord.Reader?) -> ConsoleUserRecord.Correction? {
        guard let record = reader?.record() else { return nil }
        return ConsoleUserRecord.correction(of: record, requesterUID: getuid())
    }

    /// Synchronous by nature (`HelperClient.call` waits on the XPC reply), so
    /// callers run it off the main actor.
    static func restore(mainUser: String) -> Outcome {
        let request = HelperRequest(operation: .restoreConsoleUserRecord, mainUser: mainUser)
        let reply: HelperResponse
        do {
            reply = try HelperClient.call(request, timeout: 30)
        } catch let error as HelperClientError {
            switch error {
            case .notInstalled, .notReachable:
                return .unavailable(error.description)
            case .transport(let detail):
                return .unavailable(detail)
            case .malformedReply:
                return .refused("the helper's reply could not be read")
            }
        } catch {
            return .unavailable("\(error)")
        }
        if let error = reply.error {
            // A helper from an earlier build cannot decode an operation it
            // predates; that is a reinstall, not a refusal.
            if error.code == .badRequest {
                return .unavailable("the installed helper is from an earlier version of AgentSpace")
            }
            consoleUserLog.error("the helper did not correct the console-user record: \(error.message, privacy: .public)")
            return .refused(error.message)
        }
        guard case .object(let fields)? = reply.result,
              case .bool(let restored)? = fields["restored"] else {
            return .refused("the helper's reply did not say whether the record was corrected")
        }
        var previous: uid_t?
        if case .int(let uid)? = fields["previousUID"], uid >= 0 { previous = uid_t(uid) }
        // SystemConfiguration's kSCStatusAccessError. The console-user key is
        // write-protected on macOS 27, so this is the answer every attempt gets.
        if case .int(let status)? = fields["scError"], status == 1003 {
            return .forbidden("macOS does not let other software write the console-user record (SCError \(status))")
        }
        if restored {
            consoleUserLog.log("the console-user record named another account; it names this one again")
            return .restored(from: previous)
        }
        return .consistent
    }
}
