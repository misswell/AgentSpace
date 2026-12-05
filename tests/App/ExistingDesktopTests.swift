import XCTest
import AgentSpaceCore
@testable import AgentSpaceApp

final class ExistingDesktopTests: XCTestCase {
    @MainActor
    func testSignedOutRequestReturnsNeedsLoginWithoutTouchingWorker() async {
        let result = await AccountLoginController.checkExisting(inspect: { .noSession }, prepare: { _ in
            XCTFail("A signed-out account must keep any background Worker untouched")
            return .connected
        })
        XCTAssertEqual(result, .needsLogin)
        XCTAssertEqual(result.code, "NEEDS_LOGIN")
    }

    @MainActor
    func testUnverifiedIdentityCannotPrepareOrOpen() async {
        let result = await AccountLoginController.checkExisting(inspect: { .unusable(detail: "wrong uid") }, prepare: { _ in
            XCTFail("No positive session proof")
            return .connected
        })
        guard case .repair = result else { return XCTFail("Expected inspection failure") }
    }

    @MainActor
    func testLogoutDuringPreparationCannotOpenAViewer() async {
        var sessions: [AccountLogin.SessionProbe] = [.graphicalSession, .noSession]
        let result = await AccountLoginController.checkExisting(
            inspect: { sessions.removeFirst() }, prepare: { _ in .connected })
        XCTAssertEqual(result, .needsLogin)
    }

    @MainActor
    func testReadyDesktopReusedAndSlowWorkerStartedAtMostOnce() async {
        var starts: [Bool] = []
        let result = await AccountLoginController.checkExisting(inspect: { .graphicalSession }, prepare: { mayStart in
            starts.append(mayStart)
            return starts.count == 1 ? .waiting(.workerOffline) : .connected
        }, retry: {})
        XCTAssertEqual(starts, [true, false])
        XCTAssertEqual(result, .connected)
    }

    @MainActor
    func testLockedDesktopStaysLocked() async {
        let result = await AccountLoginController.checkExisting(
            inspect: { .graphicalSession }, prepare: { _ in .waiting(.desktopLocked) })
        XCTAssertEqual(result.code, "DESKTOP_LOCKED")
    }
}
