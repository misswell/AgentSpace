import XCTest
@testable import AgentSpaceCore

final class SystemCompatibilityMonitorTests: XCTestCase {
    private typealias Monitor = SystemCompatibilityMonitor
    private let profile = UUID(uuidString: "31CCBCB5-F67F-440F-9000-EEAAFF652432")!
    private let otherProfile = UUID(uuidString: "36FD7230-3CF4-4085-B661-F10583B004B4")!

    func testReportsKnownVPNDisconnectEvenWithAnotherTunnelStillConnected() throws {
        let before = try snapshot(console: 501, status: "Connected")
        let after = try snapshot(console: 503, status: "Disconnected")
        let report = Monitor.Report(before: before, after: after)
        XCTAssertEqual(report.consoleUser, .changed)
        XCTAssertEqual(report.vpn, .changed)
        XCTAssertEqual(report.stoppedVPNProviders, ["org.openvpn.client.app"])
        XCTAssertEqual(report.defaultRoutes, .unchanged)
        XCTAssertEqual(report.dns, .unavailable)
    }

    func testMissingOrTransitionalVPNStatusDoesNotClaimItStopped() throws {
        let before = try snapshot(console: 501, status: "Connected")
        let during = try snapshot(console: 503, status: "Disconnecting")
        let unknown = Monitor.Snapshot(consoleUID: nil, interfaces: nil, defaultRoutes: nil, dns: nil, vpns: nil)
        XCTAssertTrue(Monitor.Report(before: before, after: during).stoppedVPNProviders.isEmpty)
        let report = Monitor.Report(before: before, after: unknown)
        XCTAssertTrue(report.stoppedVPNProviders.isEmpty)
        XCTAssertEqual(report.vpn, .unavailable)
        XCTAssertNil(Monitor.parseVPNList("Unexpected service list"))
    }

    func testReadsBothDefaultRoutesAndIgnoresOtherRoutes() {
        XCTAssertEqual(Monitor.defaultRoutes("""
            default 192.0.2.1 UGScg en0
            192.0.2/24 link#6 UCS en0
            default fe80::1%utun4 UGcIg utun4
            """), ["192.0.2.1 en0", "fe80::1%utun4 utun4"])
    }

    private func snapshot(console: uid_t, status: String) throws -> Monitor.Snapshot {
        let services = try XCTUnwrap(Monitor.parseVPNList("""
            Available network connection services in the current set (*=enabled):
            * (\(status)) \(profile) VPN (org.openvpn.client.app) "Site A [config]" [VPN:org.openvpn.client.app]
            * (Connected) \(otherProfile) VPN (example.vpn) "Site B" [VPN:example.vpn]
            """))
        return Monitor.Snapshot(consoleUID: console, interfaces: ["en0"], defaultRoutes: ["en0"], dns: nil, vpns: services)
    }
}
