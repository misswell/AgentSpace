import XCTest
@testable import AgentSpaceCore

/// §411: the status loop needs launchd's answer to tell a sleeping account from
/// a signed-out one, and that answer is a `launchctl print` in the root helper.
/// It is kept briefly so an idle app does not pay for it on every tick.
final class DesktopSessionAnswersTests: XCTestCase {
    private let account = UUID()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testOneAnswerStandsForTheLifetime() {
        let answers = DesktopSessionAnswers()
        var asked = 0
        func ask() -> Bool? { asked += 1; return asked == 1 ? true : false }

        XCTAssertEqual(answers.answer(for: account, now: start, ask: ask), true)
        // Five default ticks later the same answer is still the one kept.
        XCTAssertEqual(answers.answer(for: account, now: start.addingTimeInterval(9), ask: ask), true)
        XCTAssertEqual(answers.answer(
            for: account, now: start.addingTimeInterval(DesktopSessionAnswers.lifetime - 1), ask: ask), true)
        XCTAssertEqual(asked, 1, "the helper was asked again inside the lifetime")

        XCTAssertEqual(answers.answer(
            for: account, now: start.addingTimeInterval(DesktopSessionAnswers.lifetime + 1), ask: ask), false)
        XCTAssertEqual(asked, 2, "the lifetime having passed, the helper is asked again")
    }

    /// A helper that could not answer has said nothing; repeating its silence
    /// for fifteen seconds would keep a Sleeping that should have been
    /// 「待首次登录」.
    func testAFailureToAnswerIsNotRemembered() {
        let answers = DesktopSessionAnswers()
        var asked = 0
        XCTAssertNil(answers.answer(for: account, now: start) { asked += 1; return nil })
        XCTAssertNil(answers.answer(for: account, now: start) { asked += 1; return nil })
        XCTAssertEqual(asked, 2, "each tick asks again until the helper answers")
        XCTAssertEqual(answers.answer(for: account, now: start) { asked += 1; return false }, false)
        XCTAssertEqual(answers.answer(for: account, now: start) { asked += 1; return true }, false)
        XCTAssertEqual(asked, 3, "and the first real answer is then the one kept")
    }

    func testAccountsDoNotShareAnAnswerAndForgettingDropsOne() {
        let answers = DesktopSessionAnswers()
        let other = UUID()
        XCTAssertEqual(answers.answer(for: account, now: start) { true }, true)
        XCTAssertEqual(answers.answer(for: other, now: start) { false }, false)
        XCTAssertEqual(answers.answer(for: account, now: start) { false }, true)

        answers.forget(account)
        XCTAssertEqual(answers.answer(for: account, now: start) { false }, false)
        XCTAssertEqual(answers.answer(for: other, now: start) { true }, false,
                       "forgetting one account leaves the other's answer alone")
        answers.forget()
        XCTAssertEqual(answers.answer(for: other, now: start) { true }, true)
    }

    /// The lifetime is the cost control: one print per account per lifetime,
    /// and short enough that a logout stops reading Sleeping within a half
    /// minute.
    func testTheLifetimeIsLongerThanATickAndShorterThanHalfAMinute() {
        XCTAssertGreaterThan(DesktopSessionAnswers.lifetime, StatusRefresh.defaultValue,
                             "a lifetime no longer than a tick would keep nothing")
        XCTAssertLessThanOrEqual(DesktopSessionAnswers.lifetime, 30)
    }
}
