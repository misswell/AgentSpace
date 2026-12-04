import XCTest
import AgentSpaceCore

/// These tests run the shipped Worker binary against a real Unix socket. They
/// deliberately use the explicit headless mode: the point is that this endpoint
/// exists without WindowServer, not that a mock can describe it.
final class HeadlessWorkerTests: XCTestCase {
    func testHeadlessWorkerServesStatusAndExecButRefusesGUI() throws {
        let harness = try WorkerHarness(spaceName: "Headless Test")
        try harness.start(extraArguments: ["--headless"])

        let hello = try harness.call(Method.hello, token: nil)
        XCTAssertEqual(hello.result?["worker"]?["mode"]?.stringValue, WorkerMode.headless.rawValue)
        XCTAssertEqual(hello.result?["session"]?["phase"]?.stringValue, "HEADLESS_RUNNING")
        XCTAssertEqual(hello.result?["permissions"]?["screenRecording"]?.boolValue, false)
        XCTAssertEqual(hello.result?["permissions"]?["accessibility"]?.boolValue, false)
        XCTAssertEqual(hello.result?["permissions"]?["fileAccess"]?.boolValue, false)

        let status = try harness.call(Method.status)
        XCTAssertEqual(status.result?["backend"]?.stringValue, WorkerMode.headless.rawValue)
        XCTAssertEqual(status.result?["state"]?.stringValue, SpaceState.needsLogin.rawValue)
        XCTAssertEqual(status.result?["stateLabel"]?.stringValue, "Headless running")
        XCTAssertEqual(status.result?["session"]?["verdict"]?.stringValue, "noWindowServer")
        XCTAssertEqual(status.result?["capabilities"]?["gui"]?.boolValue, false)
        XCTAssertEqual(status.result?["capabilities"]?["exec"]?.boolValue, true)
        XCTAssertEqual(status.result?["clipboard"]?["bridge"]?.boolValue, false)
        XCTAssertEqual(status.result?["clipboard"]?["files"]?.boolValue, false)
        XCTAssertNil(status.result?["retinaDisplay"])

        let exec = try harness.call(Method.exec, .obj([
            "command": .string("printf headless-ok"),
            "timeoutMs": .int(5_000),
        ]))
        XCTAssertEqual(exec.result?["exitCode"]?.intValue, 0)
        XCTAssertEqual(exec.result?["stdout"]?.stringValue, "headless-ok")

        XCTAssertEqual(try harness.errorCode(Method.screenshot), .noWindowServer)
        XCTAssertEqual(try harness.errorCode(Method.input, .obj(["actions": .array([])])), .noWindowServer)
    }
}
