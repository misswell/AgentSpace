import XCTest
import AgentSpaceCore
@testable import AgentSpaceApp

/// The two Appearance switches must reach the mechanisms that actually show or
/// hide each entry point. A toggle that only writes `UserDefaults` would pass a
/// UI-only test and change nothing a person can see.
final class AppPresentationWiringTests: XCTestCase {
    private func source() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("apps/AgentSpace/App/AgentSpaceApp.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testTheMenuBarSwitchControlsTheMenuBarExtra() throws {
        let source = try source()
        XCTAssertTrue(source.contains("MenuBarExtra(isInserted: $showsMenuBarIcon)"),
                      "the menu-bar preference must drive MenuBarExtra's isInserted binding")
        XCTAssertTrue(source.contains("@AppStorage(AppPresentation.menuBarIconKey)"),
                      "the menu-bar item must read the shared key")
    }

    func testTheDockSwitchChangesTheActivationPolicyAtLaunchAndLive() throws {
        let source = try source()
        XCTAssertTrue(source.contains("NSApplication.shared.setActivationPolicy(policy)"),
                      "hiding the Dock tile is an activation-policy change")
        XCTAssertTrue(source.contains("func applicationWillFinishLaunching"),
                      "a saved off preference must apply before the app finishes launching")
        XCTAssertTrue(source.contains(".onChange(of: showsDockIcon)"),
                      "changing the switch must take effect without a relaunch")
    }

    func testBothSwitchesAreOnTheAppearancePage() throws {
        let source = try source()
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"showDockIconToggle\")"))
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"showMenuBarIconToggle\")"))
        XCTAssertTrue(source.contains("Label(\"Appearance\", systemImage: \"menubar.rectangle\")"))
    }
}
