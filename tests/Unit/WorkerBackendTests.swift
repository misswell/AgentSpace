import XCTest
@testable import AgentSpaceCore

final class WorkerBackendTests: XCTestCase {
    func testSessionPhasesNameEveryBackendOutcome() {
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: true, backend: .headless, sessionVerdict: "noWindowServer",
                desktopReady: false, desktopLocked: false,
                graphicalSession: false, hasProblem: false),
            .headlessRunning)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: true, backend: .nativeAqua, sessionVerdict: "usable",
                desktopReady: true, desktopLocked: false,
                graphicalSession: true, hasProblem: false),
            .workerReady)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: true, backend: .nativeAqua, sessionVerdict: "usable",
                desktopReady: false, desktopLocked: true,
                graphicalSession: true, hasProblem: false),
            .desktopLocked)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: false, backend: nil, sessionVerdict: nil,
                desktopReady: nil, desktopLocked: false,
                graphicalSession: true, hasProblem: false),
            .guiSessionReady)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: false, backend: nil, sessionVerdict: nil,
                desktopReady: nil, desktopLocked: false,
                graphicalSession: false, hasProblem: false),
            .needsLogin)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: false, backend: nil, sessionVerdict: nil,
                desktopReady: nil, desktopLocked: false,
                graphicalSession: nil, hasProblem: false),
            .noSession)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: true, backend: .nativeAqua, sessionVerdict: nil,
                desktopReady: nil, desktopLocked: false,
                graphicalSession: true, hasProblem: false),
            .workerStarting)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: false, backend: nil, sessionVerdict: nil,
                desktopReady: nil, desktopLocked: false,
                graphicalSession: nil, hasProblem: true),
            .failed)
        XCTAssertEqual(
            AgentSessionState.phase(
                workerOnline: true, backend: .nativeAqua, sessionVerdict: "isConsole",
                desktopReady: true, desktopLocked: false,
                graphicalSession: true, hasProblem: false),
            .failed)
        XCTAssertEqual(
            NativeAquaBackend.graphicalSessionAvailable(.absent(launchdExit: 112)),
            false)
        XCTAssertNil(
            NativeAquaBackend.graphicalSessionAvailable(.unusable(detail: "refused")))
    }

    func testHeadlessIsAFirstClassNonInputState() {
        XCTAssertEqual(
            SpaceState.effective(
                stored: .offline, workerOnline: true, sessionVerdict: "noWindowServer",
                permissionProblem: .screenRecordingDenied, hasGraphicalSession: false,
                backend: .headless),
            .needsLogin)
        XCTAssertEqual(
            SpaceState.reconciled(
                stored: .offline, workerOnline: true, accessibility: false,
                screenRecording: false, backend: .headless),
            .needsLogin)
        XCTAssertFalse(SpaceState.needsLogin.acceptsInput)
        XCTAssertEqual(
            SpaceState.effective(
                stored: .needsLogin, workerOnline: true, sessionVerdict: "usable",
                permissionProblem: nil, hasGraphicalSession: true,
                backend: .nativeAqua),
            .ready)
    }

    func testHeadlessLaunchDaemonHasNoAquaGateAndNoDisplayRestorationSetup() throws {
        let id = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let plist = HelperCommand.headlessWorkerLaunchDaemon(
            spaceID: id,
            username: "agent",
            homeDirectory: "/Users/agent",
            workerPath: HelperCommand.workerExecutionPath,
            runtimeRoot: RuntimePaths.root)

        XCTAssertTrue(plist.contains("<string>--headless</string>"))
        XCTAssertTrue(plist.contains("<key>UserName</key>"))
        XCTAssertTrue(plist.contains("<false/>"))
        XCTAssertFalse(plist.contains("LimitLoadToSessionType"))
        XCTAssertFalse(plist.contains("gui/"))

        let object = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(plist.utf8), options: [], format: nil) as? [String: Any])
        XCTAssertEqual(object["Label"] as? String, HelperCommand.workerLabel(spaceID: id))
        XCTAssertEqual(object["UserName"] as? String, "agent")
        XCTAssertEqual((object[HelperCommand.keepAliveKey] as? [String: Any])?["SuccessfulExit"] as? Bool, false)
        let args = try XCTUnwrap(object["ProgramArguments"] as? [String])
        XCTAssertTrue(args.contains("--headless"))

        let commands = HelperCommand.headlessWorkerCommands(
            spaceID: id, plistPath: "/Library/LaunchDaemons/test.plist")
        XCTAssertEqual(commands.enable, ["/bin/launchctl", "enable", commands.serviceDomain])
        XCTAssertEqual(commands.kickstart, ["/bin/launchctl", "kickstart", "-k", commands.serviceDomain])
        XCTAssertFalse(commands.disable.contains("bootout"))
        XCTAssertFalse(commands.bootstrap.contains("bootout"))
    }

    func testOldCallersDoNotOptIntoHeadlessByAccident() {
        XCTAssertEqual(
            WorkerStartDecision.decide(allowHeadless: false, aqua: .absent(launchdExit: 112)),
            .needsLogin)
        XCTAssertEqual(
            WorkerStartDecision.decide(allowHeadless: true, aqua: .absent(launchdExit: 112)),
            .headless)
        XCTAssertEqual(
            WorkerStartDecision.decide(
                allowHeadless: true,
                aqua: .graphical),
            .nativeAqua)
        XCTAssertEqual(
            WorkerStartDecision.decide(
                allowHeadless: true,
                aqua: .unusable(detail: "operation not permitted")),
            .nativeAqua)
    }

    func testAnAlreadyRunningHeadlessWorkerIsReused() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "native/AgentSpacePrivilegedHelper/Sources/AgentSpacePrivilegedHelper/HeadlessBackend.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "static func start("))
        let body = String(source[start.lowerBound...])
        let reuse = try XCTUnwrap(body.range(of:
            "if printed.ok, LaunchdDomain.jobHasRunningProcess(printed.standardOutput) {\n            return\n        }"))
        let kickstart = try XCTUnwrap(body.range(of: "commands.kickstart"))
        XCTAssertLessThan(reuse.upperBound, kickstart.lowerBound,
                          "Start must not replace a healthy headless Worker")
    }

    func testTheHelperNeverScansOrTerminatesWorkerProcesses() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = try String(contentsOf: root.appendingPathComponent(
            "native/AgentSpacePrivilegedHelper/Sources/AgentSpacePrivilegedHelper/HelperService.swift"),
            encoding: .utf8)
        XCTAssertFalse(helper.contains("/bin/ps"))
        XCTAssertFalse(helper.contains("kill(pid"))
        XCTAssertFalse(helper.contains("unmanagedWorkerPids"))
    }

    func testLaunchctlPrintWithoutPIDIsAStoppedJob() {
        let running = """
            system/com.agentspace.AgentSpace.Worker.test = {
                active count = 1
                state = running
                pid = 4242
            }
            """
        let stopped = """
            system/com.agentspace.AgentSpace.Worker.test = {
                active count = 0
                state = not running
                last exit code = 0
            }
            """
        XCTAssertTrue(LaunchdDomain.jobHasRunningProcess(running))
        XCTAssertFalse(LaunchdDomain.jobHasRunningProcess(stopped))
    }
}
