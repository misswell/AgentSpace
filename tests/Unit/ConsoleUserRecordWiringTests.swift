import Foundation
import XCTest

/// §415: guards where the console-user record is corrected, on the two sides of
/// the privileged boundary. The rule itself is `ConsoleUserRecordTests`; this
/// is the wiring — that the daemon writes only what the rule allows, and that
/// the app asks only the daemon.
final class ConsoleUserRecordWiringTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func body(of text: String, from start: String, to end: String) throws -> String {
        let opening = try XCTUnwrap(text.range(of: start), start)
        let closing = try XCTUnwrap(text.range(of: end, range: opening.upperBound..<text.endIndex), end)
        return String(text[opening.lowerBound..<closing.lowerBound])
    }

    /// The daemon asks Core whether there is a correction to make, confirms the
    /// asking process is the account it names, and writes the same dictionary
    /// `loginwindow` writes — through the same key. It switches no session,
    /// owns no display and runs no command.
    func testTheHelperWritesOnlyWhatTheRuleAllowsThroughTheOneKey() throws {
        let service = try source("native/AgentSpacePrivilegedHelper/Sources/AgentSpacePrivilegedHelper/HelperService.swift")
        let operation = try body(of: service, from: "private func restoreConsoleUserRecord(",
                                 to: "private func effectiveUID(of pid:")
        XCTAssertTrue(operation.contains("guard peerUID == requesterUID else {"),
                      "the asking process must run as the account it names")
        let identified = try XCTUnwrap(operation.range(of: "guard peerUID == requesterUID else {"))
        let decided = try XCTUnwrap(operation.range(of: "guard let correction = ConsoleUserRecord.correction(of: record, requesterUID: requesterUID) else {"))
        XCTAssertLessThan(identified.upperBound, decided.lowerBound, "identity first, then the rule")
        XCTAssertTrue(operation.contains("let key = ConsoleUserRecord.storeKey as CFString"))
        XCTAssertTrue(operation.contains("SCDynamicStoreCopyValue(store, key)"))
        XCTAssertTrue(operation.contains("SCDynamicStoreSetValue(store, key, ConsoleUserRecord.applying(correction, to: record) as CFDictionary)"),
                      "the write is the rule's dictionary, on the rule's key")
        for pattern in [#"\bchown\b"#, #"/dev/console"#, #"CGSession"#, #"\bSAC\w+"#, #"\bLFSM\w+"#,
                        #"CommandRunner"#, #"launchctl"#, #"posix_spawn"#, #"\bProcess\s*\("#, #"SCDynamicStoreRemoveValue"#] {
            XCTAssertFalse(try bodyMatches(pattern, in: operation),
                           "the correction must not contain \(pattern)")
        }
        XCTAssertTrue(service.contains("case .restoreConsoleUserRecord:\n            return restoreConsoleUserRecord(request, from: pid)"),
                      "the operation reaches its handler with the caller's pid")

        let keeper = try source("apps/AgentSpace/Services/ConsoleUserRecordKeeper.swift")
        XCTAssertTrue(keeper.contains("HelperRequest(operation: .restoreConsoleUserRecord, mainUser: mainUser)"),
                      "the app asks through the typed operation and names no other account")
        for pattern in [#"\bProcess\s*\("#, #"\bscutil\b"#, #"CGSession"#, #"\bSAC\w+"#, #"osascript"#,
                        #"\bopen\s+-"#, #"networksetup"#, #"NEVPN\w+"#] {
            XCTAssertFalse(try NSRegularExpression(pattern: pattern).firstMatch(
                in: keeper, range: NSRange(keeper.startIndex..., in: keeper)) != nil,
                "correcting the record must not script a session switch or a VPN; forbidden pattern: \(pattern)")
        }
    }

    private func bodyMatches(_ pattern: String, in text: String) throws -> Bool {
        try NSRegularExpression(pattern: pattern).firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// §416: macOS 27 answers `kSCStatusAccessError` (1003) to every write of
    /// this key. The helper reports the status, and the app stops asking instead
    /// of retrying once a minute for the life of the process.
    func testARefusedWriteIsReportedAsSuchAndStopsTheRetryLoop() throws {
        let service = try source("native/AgentSpacePrivilegedHelper/Sources/AgentSpacePrivilegedHelper/HelperService.swift")
        XCTAssertTrue(service.contains("scError: Int(status)"))
        XCTAssertTrue(service.contains("return answer(restored: false, previousUID: correction.recordedUID, scError: Int(status),"),
                      "the refusal is an answer that carries the status, not a transport error")
        let keeper = try source("apps/AgentSpace/Services/ConsoleUserRecordKeeper.swift")
        XCTAssertTrue(keeper.contains("if case .int(let status)? = fields[\"scError\"], status == 1003 {"),
                      "1003 is SystemConfiguration's kSCStatusAccessError")
        XCTAssertTrue(keeper.contains("case forbidden(String)"))
        let model = try source("apps/AgentSpace/Models/AppModel.swift")
        let ask = try XCTUnwrap(model.range(of: "guard !consoleUserRecordUnsupported else { return }"))
        let call = try XCTUnwrap(model.range(of: "ConsoleUserRecordKeeper.restore(mainUser: mainUser)"))
        XCTAssertLessThan(ask.lowerBound, call.lowerBound, "a final refusal is not asked again")
        XCTAssertTrue(model.contains("if case .forbidden = outcome {\n            consoleUserRecordUnsupported = true"))
    }

    /// The record is read off the main actor on every status tick, and the
    /// helper is asked right after a login finishes rather than at the next
    /// tick. A refusal is reported; a missing helper is left to the helper
    /// state that already reports it.
    func testTheAppReadsTheRecordOnEveryTickAndAsksRightAfterALogin() throws {
        let model = try source("apps/AgentSpace/Models/AppModel.swift")
        let tick = try body(of: model, from: "func pollStatus() async {", to: "func runStatusPolling() async {")
        XCTAssertTrue(tick.contains("ConsoleUserRecordKeeper.correction(consoleUserReader)"),
                      "the tick reads the record inside the detached task")
        let detached = try XCTUnwrap(tick.range(of: "await Task.detached(priority: .utility) {"))
        let read = try XCTUnwrap(tick.range(of: "ConsoleUserRecordKeeper.correction(consoleUserReader)"))
        XCTAssertLessThan(detached.lowerBound, read.lowerBound, "configd is a round trip and is not made on the main actor")
        XCTAssertTrue(tick.contains("await reconcileConsoleUserRecord(outcome.consoleUser)"))

        let prepare = try body(of: model, from: "func prepareAccountAfterLogin(", to: "func openSystemSettings(")
        XCTAssertTrue(prepare.contains("await self?.reconcileConsoleUserRecord(correction)"),
                      "a finished login asks now, not at the next tick")

        let reconcile = try body(of: model, from: "private func reconcileConsoleUserRecord(", to: "func runStatusPolling() async {")
        XCTAssertTrue(reconcile.contains("ConsoleUserRecordKeeper.restore(mainUser: mainUser)"))
        let refused = try XCTUnwrap(reconcile.range(of: "if case .refused(let detail) = outcome, !consoleUserRecordRefusalShown, lastError == nil {"))
        let shown = try XCTUnwrap(reconcile.range(of: "consoleUserRecordRefusalShown = true",
                                                  range: refused.upperBound..<reconcile.endIndex))
        XCTAssertLessThan(refused.upperBound, shown.lowerBound, "a refusal is said once per episode, not once per retry")
        let consistent = try XCTUnwrap(reconcile.range(of: "guard correction != nil else {"))
        XCTAssertTrue(consistent.lowerBound < refused.lowerBound
                      && reconcile[consistent.lowerBound...].prefix(220).contains("consoleUserRecordRefusalShown = false"),
                      "the next episode is reported again")
        XCTAssertTrue(reconcile.contains("Date().timeIntervalSince(asked) < Self.consoleUserRecordRetryInterval"),
                      "a helper that keeps refusing is not asked on every tick")
    }
}
