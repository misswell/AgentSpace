import XCTest
@testable import AgentSpaceApp

final class SignInWindowCloseTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func testSignInNeverQuitsScreenSharingOrGuessesWindowOwnership() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        XCTAssertFalse(controller.contains(".terminate()"))
        XCTAssertFalse(controller.contains("visibleWindowsOwned"))
        XCTAssertFalse(controller.contains("closeTemporarySystemWindow"))
    }

    func testClosingPanelKeepsExistingConnectionUntilItsWindowCloses() throws {
        let panel = try source("apps/AgentSpace/Views/AgentSignInPanel.swift")
        XCTAssertTrue(panel.contains("controller.stop(preserveConnection: true)"))
        XCTAssertTrue(panel.contains("Close the Screen Sharing window when you no longer need it."))
    }
}
