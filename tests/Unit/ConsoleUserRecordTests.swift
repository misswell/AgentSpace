import XCTest
@testable import AgentSpaceCore

/// §415. The record below is the one this Mac held on 2026-12-05 at 21:56,
/// after a Screen Sharing login for the agent account at 10:41: its top level
/// named `agentuse`, its own per-session flag put `guofeng` on the console, and
/// OpenVPN Connect's tunnel extension — which watches this key — refused the
/// human's tunnel all day.
final class ConsoleUserRecordTests: XCTestCase {
    /// Shaped as configd holds it: the flags are the numbers 0 and 1, not
    /// booleans (`kCGSSessionOnConsoleKey = 1` in the live record).
    private func session(_ name: String, uid: UInt32, onConsole: Bool) -> [String: Any] {
        [
            "kCGSSessionUserIDKey": NSNumber(value: Int(uid)),
            "kCGSSessionUserNameKey": name,
            "kCGSSessionGroupIDKey": NSNumber(value: 20),
            "kCGSSessionOnConsoleKey": NSNumber(value: onConsole ? 1 : 0),
            "kCGSessionLoginDoneKey": NSNumber(value: 1),
        ]
    }

    private func record(uid: UInt32?, sessions: [[String: Any]]) -> [String: Any] {
        var record: [String: Any] = ["SessionInfo": sessions]
        if let uid { record["Name"] = "agentuse"; record["UID"] = Int(uid); record["GID"] = 20 }
        return record
    }

    private var measured: [String: Any] {
        record(uid: 503, sessions: [
            session("agentuse", uid: 503, onConsole: false),
            session("guofeng", uid: 501, onConsole: true),
        ])
    }

    func testTheRecordIsCorrectedForTheAccountThatIsOnTheConsole() {
        let correction = ConsoleUserRecord.correction(of: measured, requesterUID: 501)
        XCTAssertEqual(correction, .init(name: "guofeng", uid: 501, gid: 20, recordedUID: 503))
    }

    func testOnlyTheAskingAccountCanBeTheTargetAndOnlyWhileItIsOnTheConsole() {
        // The agent account asks: its session is not the one at the keyboard.
        XCTAssertNil(ConsoleUserRecord.correction(of: measured, requesterUID: 503))
        // A third account asks.
        XCTAssertNil(ConsoleUserRecord.correction(of: measured, requesterUID: 502))
        // The human is at the keyboard but the agent account was switched to
        // by hand: the record and the console agree, and that is the truth.
        let switched = record(uid: 503, sessions: [
            session("agentuse", uid: 503, onConsole: true),
            session("guofeng", uid: 501, onConsole: false),
        ])
        XCTAssertNil(ConsoleUserRecord.correction(of: switched, requesterUID: 501))
        XCTAssertNil(ConsoleUserRecord.correction(of: switched, requesterUID: 503),
                     "the record already names the account on the console")
    }

    func testARecordThatDoesNotSayWhoIsOnTheConsoleIsLeftAlone() {
        // The login window: a session with no account behind it.
        let loginWindow = record(uid: nil, sessions: [
            ["kCGSSessionUserNameKey": "loginwindow", "kCGSSessionOnConsoleKey": true],
        ])
        XCTAssertNil(ConsoleUserRecord.correction(of: loginWindow, requesterUID: 501))
        // Two sessions claiming the console is not a state to interpret.
        let both = record(uid: 503, sessions: [
            session("agentuse", uid: 503, onConsole: true),
            session("guofeng", uid: 501, onConsole: true),
        ])
        XCTAssertNil(ConsoleUserRecord.correction(of: both, requesterUID: 501))
        XCTAssertNil(ConsoleUserRecord.correction(of: record(uid: 503, sessions: []), requesterUID: 501))
        // No uid at the top level is "cleared", which the software watching the
        // record already tolerates; only a named different account is wrong.
        XCTAssertNil(ConsoleUserRecord.correction(of: record(uid: nil, sessions: [
            session("guofeng", uid: 501, onConsole: true),
        ]), requesterUID: 501))
    }

    func testTheRecordNamesTheAccountAgainAndNothingElseInItMoves() throws {
        let correction = try XCTUnwrap(ConsoleUserRecord.correction(of: measured, requesterUID: 501))
        let corrected = ConsoleUserRecord.applying(correction, to: measured)
        XCTAssertEqual(corrected["Name"] as? String, "guofeng")
        XCTAssertEqual(ConsoleUserRecord.recordedUID(of: corrected), 501)
        XCTAssertEqual((corrected["GID"] as? NSNumber)?.intValue, 20)
        let before = try XCTUnwrap(measured["SessionInfo"] as? NSArray)
        let after = try XCTUnwrap(corrected["SessionInfo"] as? NSArray)
        XCTAssertTrue(after.isEqual(to: before), "every session entry is loginwindow's and stays as it wrote it")
        XCTAssertNil(ConsoleUserRecord.correction(of: corrected, requesterUID: 501),
                     "the corrected record needs no second correction")
    }

    func testTheRecordIsReadThroughConfigdAndAsksForTheOneKey() throws {
        XCTAssertEqual(ConsoleUserRecord.storeKey, "State:/Users/ConsoleUser")
        // Readable without root on any Mac: the key exists whenever a session
        // does, and a test host always has one.
        let record = try XCTUnwrap(ConsoleUserRecord.current(), "configd holds no console-user record")
        XCTAssertNotNil(record["SessionInfo"], "the record carries the session list")
        let reader = try XCTUnwrap(ConsoleUserRecord.Reader())
        XCTAssertNotNil(reader.record())
    }

    func testARecordBuiltWithBooleansIsReadTheSameWay() {
        var swift = measured
        var sessions = swift["SessionInfo"] as? [[String: Any]] ?? []
        guard sessions.count == 2 else { return XCTFail("the measured record has two sessions") }
        for index in sessions.indices {
            let flag = (sessions[index]["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue == true
            sessions[index]["kCGSSessionOnConsoleKey"] = flag
        }
        swift["SessionInfo"] = sessions
        XCTAssertEqual(ConsoleUserRecord.correction(of: swift, requesterUID: 501),
                       ConsoleUserRecord.correction(of: measured, requesterUID: 501))
    }

    func testTheLiveRecordAndTheRuleAgreeOnWhoIsOnTheConsole() throws {
        let record = try XCTUnwrap(ConsoleUserRecord.current(), "configd holds no console-user record")
        let sessions = try XCTUnwrap(record["SessionInfo"] as? [[String: Any]])
        let flagged = sessions.filter { ($0["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue == true }
        // Read without the rule, then with it. A Mac at its login window has no
        // account on the console and neither answer claims one.
        guard flagged.count == 1,
              let uid = (flagged[0]["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value else {
            XCTAssertNil(ConsoleUserRecord.consoleSession(of: record)); return
        }
        XCTAssertEqual(ConsoleUserRecord.consoleSession(of: record)?.uid, uid)
        // And the decision follows: this account's session on the console with
        // the record naming someone else is the one state that is corrected.
        XCTAssertEqual(ConsoleUserRecord.correction(of: record, requesterUID: getuid()) != nil,
                       uid == getuid() && ConsoleUserRecord.recordedUID(of: record) != getuid())
    }

    func testAUidStoredAsTextIsStillAUidAndABooleanNeverIs() {
        var text = measured
        text["UID"] = "503"
        XCTAssertEqual(ConsoleUserRecord.correction(of: text, requesterUID: 501)?.recordedUID, 503)
        text["UID"] = true
        XCTAssertNil(ConsoleUserRecord.recordedUID(of: text))
        text["UID"] = "not a number"
        XCTAssertNil(ConsoleUserRecord.recordedUID(of: text))
    }
}
