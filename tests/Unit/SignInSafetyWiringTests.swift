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
    }

    /// The restored sign-in path is explicit and one-purpose: Apple's client
    /// authenticates through a loopback relay, while every destination is
    /// constrained by the typed URL builder and every success still requires a
    /// fresh target-UID session probe.
    func testExplicitScreenSharingSignInUsesOnlyTheLoopbackVirtualDisplayPath() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        XCTAssertTrue(controller.contains("ScreenSharingRelay()"))
        XCTAssertTrue(controller.contains("AccountLogin.url(username: account.username, port: port, virtualDisplay: true)"))
        XCTAssertTrue(controller.contains("NSWorkspace.shared.open([url]"))
        XCTAssertTrue(controller.contains("AccountLogin.permits"))
        XCTAssertFalse(controller.contains("vnc://"))
        XCTAssertFalse(controller.contains("NSWorkspace.shared.open(URL(fileURLWithPath:"))
        let panel = try source("apps/AgentSpace/Views/AgentSignInPanel.swift")
        XCTAssertTrue(panel.contains("connectExistingAgentDesktop"))
        XCTAssertTrue(panel.contains("openAgentSystemSignIn"))
        XCTAssertTrue(panel.contains("controller.startScreenSharing()"))
        let viewer = try source("apps/AgentSpace/Views/DesktopViewerWindowController.swift")
        XCTAssertTrue(viewer.contains("AccountLoginController.resolve"))
        XCTAssertTrue(viewer.contains("case .connected:"))
    }

    /// Open Desktop is the primary one-click action. A missing Aqua session
    /// must hand that same click to Apple's explicit login instead of stopping
    /// at a NEEDS_LOGIN alert and making the person find a second control.
    func testOpenDesktopStartsTheExplicitLoginWhenNoSessionExists() throws {
        let viewer = try source("apps/AgentSpace/Views/DesktopViewerWindowController.swift")
        XCTAssertTrue(viewer.contains("if result == .needsLogin || result == .locked"))
        XCTAssertTrue(viewer.contains("startScreenSharingIfNeeded(for: space, model: model)"))
        XCTAssertTrue(viewer.contains("controller.startScreenSharing("))
        XCTAssertTrue(viewer.contains("onClosed: {"))
        XCTAssertTrue(viewer.contains("screenSharingControllers.removeValue(forKey: space.id)"))
        XCTAssertTrue(viewer.contains("self.showVerifiedDesktop(for: space, model: model)"))
        XCTAssertTrue(viewer.contains("model.lastError = AppModel.PresentedError("))
    }

    /// §411: the helper is named as stale before it is asked anything. On
    /// 2026-12-04 a helper from the previous release answered a signed-out
    /// account "uninspectable" five reinstalls in a row, and nothing said the
    /// account was signed out.
    func testAStaleHelperIsNamedBeforeItIsAskedAboutTheSession() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        let start = try XCTUnwrap(controller.range(of: "static func resolve(account: AgentAccount, model: AppModel) async -> Resolution {"))
        let asked = try XCTUnwrap(controller.range(of: "inspect: { await inspectSession(for: account) }"))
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

    /// §414: the end of a wait writes no phase. `note(nil)` mapped a nil wait to
    /// `.finishing` after the success branch had already recorded `.connected`,
    /// so the sign-in panel went on reading 「Preparing the agent worker…」, its
    /// Open Desktop button never appeared, and closing it stopped the relay
    /// instead of preserving the connection.
    func testAFinishedWaitKeepsTheConnectedPhase() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        let note = try XCTUnwrap(controller.range(of: "private func note("))
        let body = String(controller[note.lowerBound...].prefix(900)).filter { !$0.isWhitespace }
        XCTAssertFalse(body.contains("?? .finishing"), "a nil wait must not write a phase")
        XCTAssertTrue(body.contains("ifletnext{screenSharingPhase=.waiting(next)}"),
                      "only a reason moves the phase to waiting")

        let launch = try XCTUnwrap(controller.range(of: "func startScreenSharing("))
        let success = try XCTUnwrap(
            controller.range(of: "case .connected:", range: launch.upperBound..<controller.endIndex),
            "the success branch of the Screen Sharing path")
        let branch = String(controller[success.lowerBound...].prefix(260))
        let logged = try XCTUnwrap(branch.range(of: "self.note(nil)"))
        let phase = try XCTUnwrap(branch.range(of: "self.screenSharingPhase = .connected"))
        XCTAssertLessThan(logged.upperBound, phase.lowerBound, "the wait ends before the success is recorded")

        // A session that already exists is not a wait at all.
        let opened = try XCTUnwrap(
            controller.range(of: "guard opened else {", range: launch.upperBound..<controller.endIndex))
        let afterOpening = String(controller[opened.upperBound...].prefix(700))
        XCTAssertFalse(afterOpening.contains(".waiting(initialSession"),
                       "`.waiting(nil)` is not a state the panel can draw")
    }

    /// §417: Apple's virtual display rewrites the physical panel's mode. The
    /// app holds the person's mode across the whole sign-in and puts it back on
    /// every way out — success, failure, or the panel closing.
    func testTheSignInPutsThePhysicalDisplayBackOnEveryWayOut() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        let open = try XCTUnwrap(controller.range(of: "NSWorkspace.shared.open([url], withApplicationAt:"))
        let capture = try XCTUnwrap(controller.range(of: "self.physicalDisplay = MainDisplayModeSnapshot.capture()"))
        XCTAssertLessThan(capture.lowerBound, open.lowerBound, "the mode must be captured before the window can change it")

        for call in ["private func fail(_ message: String) {",
                     "private func failRepair(_ message: String) {",
                     "func stop(preserveConnection: Bool = false) {"] {
            let start = try XCTUnwrap(controller.range(of: call))
            XCTAssertTrue(String(controller[start.lowerBound...].prefix(120)).contains("restorePhysicalDisplay()"),
                          "\(call) must restore the display")
        }
        let connected = try XCTUnwrap(controller.range(of: "case .connected:", range: open.upperBound..<controller.endIndex))
        XCTAssertTrue(String(controller[connected.lowerBound...].prefix(120)).contains("self.restorePhysicalDisplay()"))

        let guardFile = try source("shared/Core/Sources/AgentSpaceCore/DisplayModeGuard.swift")
        XCTAssertTrue(guardFile.contains("CGConfigureDisplayWithDisplayMode(configuration, displayID, mode, nil)"))
        XCTAssertTrue(guardFile.contains("CGCompleteDisplayConfiguration(configuration, .permanently)"))
    }

    /// §416: the session that survives a closed Screen Sharing window has no
    /// display. Opening a viewer on it is what flickered; Open Desktop must
    /// reopen the system client instead, and an open viewer must close itself.
    func testADisplayLessDesktopReopensTheSystemClientInsteadOfAnEmptyViewer() throws {
        let viewer = try source("apps/AgentSpace/Views/DesktopViewerWindowController.swift")
        XCTAssertTrue(viewer.contains("result == .needsLogin || result == .locked || result == .noDisplay"),
                      "a display-less session takes the same one-click path as a missing one")
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        XCTAssertTrue(controller.contains("case .noDisplay: return .noDisplay"))
        XCTAssertTrue(controller.contains("case .noDisplay: return \"NO_DISPLAY\""))
        let view = try source("apps/AgentSpace/Views/DesktopViewerView.swift")
        let close = try XCTUnwrap(view.range(of: "!snapshot.hasDisplay"))
        let shut = try XCTUnwrap(view.range(of: "DesktopViewerWindowManager.shared.close(for: id)"))
        XCTAssertLessThan(close.lowerBound, shut.lowerBound, "the viewer closes because of the display, not beside it")
        XCTAssertTrue(view.contains("snapshot.workerOnline, snapshot.sessionVerdict == \"usable\", !snapshot.hasDisplay"),
                      "only a live session with no display closes the viewer; a sleeping one has its own state")
    }

    /// §414: a system window closed before the account signs in must not
    /// deaden the next Open Desktop click. The retained controller used to be
    /// a reason to do nothing by itself, for as long as its wait lasted.
    func testAnAbandonedWaitLetsTheNextClickOpenTheSystemClientAgain() throws {
        let viewer = try source("apps/AgentSpace/Views/DesktopViewerWindowController.swift")
        let launch = try XCTUnwrap(viewer.range(of: "private func startScreenSharingIfNeeded("))
        let body = String(viewer[launch.lowerBound...].prefix(1500))
        let kept = try XCTUnwrap(body.range(of: "guard retained.systemClientAbandoned else { return }"))
        let stopped = try XCTUnwrap(body.range(of: "retained.stop()"))
        let started = try XCTUnwrap(body.range(of: "controller.startScreenSharing("))
        XCTAssertLessThan(kept.upperBound, stopped.lowerBound, "a retained attempt with its window open is left alone")
        XCTAssertLessThan(stopped.upperBound, started.lowerBound, "an abandoned one is stopped before the client opens again")
        XCTAssertFalse(body.contains("guard screenSharingControllers[space.id] == nil else { return }"))

        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        let abandoned = try XCTUnwrap(controller.range(of: "var systemClientAbandoned: Bool {"))
        let rule = String(controller[abandoned.lowerBound...].prefix(900)).filter { !$0.isWhitespace }
        XCTAssertTrue(rule.contains("guardwait!=nil,letrelay,letopened=systemClientOpenedAtelse{returnfalse}"),
                      "only a wait that has already opened the system window can be abandoned")
        XCTAssertTrue(rule.contains(">Self.systemClientAttachGrace"),
                      "the client gets the time to launch and attach before it counts as missing")
        XCTAssertTrue(rule.contains("return!relay.isForwarding"),
                      "an attached system client means the person still has the window")

        let relay = try source("shared/Core/Sources/AgentSpaceCore/ScreenSharingRelay.swift")
        XCTAssertTrue(relay.contains("public var isForwarding: Bool { queue.sync { !connections.isEmpty } }"),
                      "the answer is the forwarded pair, read on the relay's own queue")
    }
}
