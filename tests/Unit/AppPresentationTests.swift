import XCTest
import Foundation
import AgentSpaceCore

/// The two entry-point preferences people can turn off.
///
/// A missing key must mean "shown", not "off": these switches arrived after
/// people were already using the app, and a missing key is what every existing
/// install has. The key names are pinned because they are persisted state, not
/// an implementation detail.
final class AppPresentationTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "AppPresentationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testMissingPreferencesMeanVisible() {
        XCTAssertTrue(AppPresentation.showsDockIcon(in: defaults))
        XCTAssertTrue(AppPresentation.showsMenuBarIcon(in: defaults))
    }

    func testAnExplicitOffStaysOff() {
        defaults.set(false, forKey: AppPresentation.dockIconKey)
        defaults.set(false, forKey: AppPresentation.menuBarIconKey)

        XCTAssertFalse(AppPresentation.showsDockIcon(in: defaults))
        XCTAssertFalse(AppPresentation.showsMenuBarIcon(in: defaults))
    }

    func testTheStoredKeysAreStable() {
        XCTAssertEqual(AppPresentation.dockIconKey, "showDockIcon")
        XCTAssertEqual(AppPresentation.menuBarIconKey, "showMenuBarIcon")
    }
}
