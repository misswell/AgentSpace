import XCTest
@testable import AgentSpaceCore
import CoreGraphics

/// §417: Apple's Screen Sharing virtual display rewrites the physical panel's
/// own mode. The guard exists to put it back, and the one property it relies on
/// — a captured mode still applying after that rewrite — was measured on this
/// Mac on 2026-12-06.
final class DisplayModeGuardTests: XCTestCase {
    func testTheSignatureComparesEveryPartOfTheMode() {
        let base = DisplayModeSignature(width: 1800, height: 1169, pixelWidth: 3600, pixelHeight: 2338, refreshRate: 120)
        XCTAssertEqual(base, DisplayModeSignature(width: 1800, height: 1169, pixelWidth: 3600, pixelHeight: 2338, refreshRate: 120))
        XCTAssertNotEqual(base, DisplayModeSignature(width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 120))
        XCTAssertNotEqual(base, DisplayModeSignature(width: 1800, height: 1169, pixelWidth: 3600, pixelHeight: 2338, refreshRate: 60),
                          "a refresh change is a different mode")
        XCTAssertNotEqual(base, DisplayModeSignature(width: 1800, height: 1169, pixelWidth: 1800, pixelHeight: 1169, refreshRate: 120),
                          "1x and 2x at the same point size are different modes")
    }

    /// A live machine always has a main display; capturing it is what the app
    /// does before opening Apple's window, and restoring an unchanged mode is a
    /// no-op rather than a reconfiguration.
    func testACapturedModeIsCurrentAndRestoringItChangesNothing() throws {
        let snapshot = try XCTUnwrap(MainDisplayModeSnapshot.capture())
        XCTAssertTrue(snapshot.isStillCurrent)
        XCTAssertTrue(snapshot.restore(), "restoring the mode already in force must not fail")
        XCTAssertTrue(snapshot.isStillCurrent)
        XCTAssertGreaterThan(snapshot.signature.width, 0)
        XCTAssertGreaterThan(snapshot.signature.pixelWidth, 0)
    }
}
