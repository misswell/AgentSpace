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

    /// §411: the helper is named as stale before it is asked anything. On
    /// 2026-12-04 a helper from the previous release answered a signed-out
    /// account "uninspectable" five reinstalls in a row, and nothing said the
    /// account was signed out.
    func testAStaleHelperIsNamedBeforeItIsAskedAboutTheSession() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        let start = try XCTUnwrap(controller.range(of: "private func start(screenSharing: Bool) {"))
        let asked = try XCTUnwrap(controller.range(of: "let initialSession = await Self.inspectSession(for: self.account)"))
        let staleness = try XCTUnwrap(controller.range(of: "if model.helperState.isStaleBinary {"))
        XCTAssertTrue(start.lowerBound < staleness.lowerBound && staleness.upperBound < asked.lowerBound,
                      "recheckHelper's staleness verdict must come before the session probe")
        XCTAssertTrue(controller.contains("await model.recheckHelper()"))
    }

    /// §411: on the offline path the helper's answer about a desktop session
    /// comes first, and the process lookup is only the fallback for a helper
    /// that could not answer.
    func testTheOfflineStateAsksTheHelperBeforeCountingProcesses() throws {
        let service = try source("apps/AgentSpace/Services/SpaceService.swift")
        let state = try XCTUnwrap(service.range(of: "var effectiveState: SpaceState {"))
        let derivation = String(service[state.lowerBound...].prefix(900))
        XCTAssertTrue(derivation.contains("graphicalSession ?? SystemSessions.hasLiveProcesses(uid: space.uid)"),
                      "a signed-out account still owns daemons; launchd's answer has to come first")
        let question = try XCTUnwrap(service.range(of: "static func desktopSession(of space: AgentAccount) -> Bool? {"))
        let body = String(service[question.lowerBound...].prefix(1400))
        XCTAssertTrue(body.contains("AccountLogin.probe(try? HelperClient.call(request, timeout: 5), for: space)"),
                      "the three outcomes are the ones the sign-in sheet already branches on")
        XCTAssertTrue(body.contains("case .unusable: return nil"),
                      "a helper that cannot answer must not be read as a session or its absence")
        XCTAssertTrue(body.contains("desktopSessionAnswers.answer(for: space.id)"),
                      "the status loop ticks every three seconds; the print must not run on each")
        let snapshot = try XCTUnwrap(service.range(of: "func snapshot(for space: AgentAccount"))
        let offline = String(service[snapshot.lowerBound...].prefix(3600))
        let asked = try XCTUnwrap(offline.range(of: "if !Thread.isMainThread {"),
                                  "reload() runs on the main actor and makes no helper call on purpose")
        XCTAssertTrue(offline[asked.lowerBound...].prefix(260).contains("snapshot.graphicalSession = Self.desktopSession(of: space)"),
                      "the question belongs to the offline path, off the main thread")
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
