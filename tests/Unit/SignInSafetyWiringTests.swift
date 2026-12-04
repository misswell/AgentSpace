import Foundation
import XCTest

/// Guards the production call sites even when the App test target is not run.
final class SignInSafetyWiringTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func matches(_ pattern: String, in text: String) throws -> Bool {
        let expression = try NSRegularExpression(pattern: pattern)
        return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func testSignInDoesNotTerminateScreenSharingOrGuessWindowOwnership() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        for pattern in [#"\.\s*(?:forceTerminate|terminate)\s*\("#,
                        #"\b(?:NSRunningApplication|CGWindowListCopyWindowInfo|AXUIElementCreateApplication)\b"#,
                        #"\b(?:kill|killall|pkill)\s*\("#] {
            XCTAssertFalse(try matches(pattern, in: controller),
                           "Sign-in must leave Screen Sharing windows to their owner; forbidden pattern: \(pattern)")
        }
        let panel = try source("apps/AgentSpace/Views/AgentSignInPanel.swift")
        XCTAssertTrue(panel.contains("controller.stop(preserveConnection: true)"),
                      "Closing the panel must preserve an established Screen Sharing connection")
    }

    func testExistingDesktopIsDefaultAndCannotReachScreenSharing() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        let panel = try source("apps/AgentSpace/Views/AgentSignInPanel.swift")
        XCTAssertTrue(controller.contains("func start() { start(screenSharing: false) }"))
        let existing = try XCTUnwrap(controller.range(of: "if !screenSharing {"))
        let relay = try XCTUnwrap(controller.range(of: "guard await ScreenSharingRelay.isAvailable()"))
        let reuse = String(controller[existing.lowerBound..<relay.lowerBound])
        XCTAssertTrue(controller.contains("return AccountLogin.probe(try HelperClient.call"))
        XCTAssertTrue(reuse.contains("guard initialSession == .graphicalSession"))
        XCTAssertTrue(reuse.contains("prepareAccountAfterLogin"))
        XCTAssertFalse(reuse.contains("NSWorkspace.shared.open"))
        XCTAssertTrue(reuse.contains("return"))
        XCTAssertTrue(panel.contains("Button(\"Use Existing Desktop\") { controller.start() }"))
        XCTAssertTrue(panel.contains("Button(\"Open with Screen Sharing\") { controller.startScreenSharing() }"))
    }

    func testProductionAppAndCLIHaveNoLegacyAliasMutationCalls() throws {
        for path in ["apps/AgentSpace", "native/AgentSpaceCLI/Sources"] {
            let directory = root.appendingPathComponent(path)
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
            var swiftFiles = 0
            for case let file as URL in enumerator where file.pathExtension == "swift" {
                swiftFiles += 1
                let text = try String(contentsOf: file, encoding: .utf8)
                XCTAssertFalse(try matches(#"\.\s*(?:addLoopbackAlias|removeLoopbackAlias)\b"#, in: text),
                               "Legacy loopback alias mutation must not be called by production code: \(file.path)")
            }
            XCTAssertGreaterThan(swiftFiles, 0, "No production Swift files found in \(path)")
        }
    }

    func testLoginControllerDoesNotInvokeNetworkConfigurationMutators() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        for pattern in [#"\b(?:Process|NSTask)\s*\("#,
                        #"\b(?:system|popen|posix_spawn|execve|execv|execvp)\s*\("#,
                        #"\b(?:networksetup|scutil|ifconfig|route|NEVPNManager|NEDNSSettingsManager)\b"#,
                        #"\.\s*(?:addLoopbackAlias|removeLoopbackAlias)\b"#] {
            XCTAssertFalse(try matches(pattern, in: controller),
                           "Login must not change VPN, DNS, routes, or network aliases; forbidden pattern: \(pattern)")
        }
    }
}
