import Foundation
import XCTest

/// The sign-in sheet's helper failures must end in the button that fixes them.
///
/// Measured on 2026-10-20: the owner's screen showed 「特权助手无法检查此账号。请在
/// AgentSpace 中安装或修复助手，然后重试。」 inside the dialog while the fix lived in
/// another window. A sentence that names a place is not a control; these tests
/// hold the three helper-related failures to one repair path, the button that
/// runs it, and the retry that follows a successful swap.
final class SignInHelperRepairTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tests/Unit
            .deletingLastPathComponent()   // tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent(relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("\(relativePath) is not in this checkout")
        }
        return text
    }

    private func flat(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    /// Whitespace-stripped body of a function, from its declaration to the first
    /// line that is only four spaces and a closing brace. Mirrors
    /// `HelperRegistrationRetryTests`; the controller's methods sit at that depth.
    private func body(of function: String, in source: String) -> String {
        guard let start = source.range(of: "func \(function)(") else {
            XCTFail("source no longer has \(function)(")
            return ""
        }
        let after = source[start.lowerBound...]
        guard let end = after.range(of: "\n    }\n") else {
            XCTFail("could not find the end of \(function)(")
            return ""
        }
        return String(after[..<end.upperBound]).filter { !$0.isWhitespace }
    }

    func testOnlyAnUnverifiableOrStaleHelperOffersRepair() throws {
        let controller = flat(try source("apps/AgentSpace/Services/AccountLoginController.swift"))
        XCTAssertTrue(controller.contains("ifmodel.helperState.isStaleBinary{return.repair("))
        XCTAssertTrue(controller.contains("case.noSession:return.needsLogin"))
        XCTAssertTrue(controller.contains("ifcase.repair=result{returntrue}"))
    }

    /// The button's work is the awaited swap, and a successful swap resumes the
    /// sign-in that was blocked. Anything less leaves the person to press the
    /// sign-in button again on a state they cannot tell changed.
    func testRepairAwaitsTheSwapAndThenRetriesSignIn() throws {
        let controller = try source("apps/AgentSpace/Services/AccountLoginController.swift")
        let repair = body(of: "repairHelper", in: controller)
        XCTAssertTrue(repair.contains("awaitmodel.reinstallHelperNow("),
                      "the repair must wait for the swap rather than fire and forget")
        XCTAssertTrue(repair.contains("guardrepairedelse{return}"),
                      "a refused swap must keep the sheet in its failure state")
        XCTAssertTrue(repair.contains("self.start()"),
                      "a successful swap must retry the original connection method")

        let model = try source("apps/AgentSpace/Models/AppModel.swift")
        let swap = body(of: "reinstallHelperNow", in: model)
        XCTAssertFalse(model.contains("privatefuncreinstallHelperNow"),
                       "the sheet calls this swap, so it cannot be private")
        XCTAssertTrue(swap.contains("registerDaemon(attempts:HelperRegistrationRetry.maximumAttempts"),
                      "the sign-in repair shares the retrying swap")
        XCTAssertTrue(swap.contains("helperFailure=presented"),
                      "a refused swap has to reach the sheet, where no alert can present over it (§269)")
    }

    /// The control itself: a button in the sheet's action row, its own handle,
    /// and no dead "try again" beside it while the helper is what is broken.
    func testTheSheetDrawsTheRepairInsteadOfASecondFutileAttempt() throws {
        let panel = flat(try source("apps/AgentSpace/Views/AgentSignInPanel.swift"))
        XCTAssertTrue(panel.contains("controller.repairHelper()"),
                      "the sheet's button must run the repair itself")
        XCTAssertTrue(panel.contains("Text(\"ReinstallHelper…\")"),
                      "the button names the action the person already knows")
        XCTAssertTrue(panel.contains("accessibilityIdentifier(\"signInReinstallHelperButton\")"),
                      "the sheet's handle is its own and long enough for the shipped-bytes check")
        XCTAssertTrue(panel.contains("ifcontroller.needsHelperRepair{"),
                      "the repair button renders only for helper failures")
        XCTAssertTrue(panel.contains("}else{ifsnapshot?.workerOnline==false{"),
                      "normal controls stay outside the repair branch")
        XCTAssertTrue(panel.contains("HelperFailureBanner()"),
                      "a refused repair has to be visible inside the sheet")
        XCTAssertTrue(panel.contains("ProgressView(\"Reinstalling…\")"),
                      "the button reports the swap's progress where it was pressed")
    }
}
