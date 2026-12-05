import XCTest
@testable import AgentSpaceCore

/// §418: a viewer whose display never delivers a frame must stop reconnecting.
/// Measured 2026-12-06 at 00:42: the agent session reported a healthy display
/// after its Screen Sharing window was gone, and the viewer reconnected every
/// five seconds forever while WindowServer logged `display = NULL`.
final class FrameStarvationTests: XCTestCase {
    func testFourSilentConnectionsEndTheLoop() {
        var policy = FrameStarvationPolicy()
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertTrue(policy.record(deliveredFrames: false), "the fourth silent connection is the last")
        XCTAssertEqual(policy.consecutiveSilentConnections, 4)
    }

    func testAnyDeliveredFrameResetsTheCount() {
        var policy = FrameStarvationPolicy()
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertFalse(policy.record(deliveredFrames: true), "a working connection proves the display")
        XCTAssertEqual(policy.consecutiveSilentConnections, 0)
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertFalse(policy.record(deliveredFrames: false))
        XCTAssertTrue(policy.record(deliveredFrames: false))
    }
}
