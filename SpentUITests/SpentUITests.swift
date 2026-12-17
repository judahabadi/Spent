import XCTest

final class SpentUITests: XCTestCase {

    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        app.launch()
    }

    func testOnboardingFlowVisible() {
        // First launch should show onboarding
        XCTAssertTrue(app.staticTexts["Every minute costs\nyou something."].waitForExistence(timeout: 5))
    }

    func testStartFreeTrialButtonExists() {
        XCTAssertTrue(app.buttons["Start Free Trial"].waitForExistence(timeout: 5))
    }

    func testStartFreeTrialAdvancesToRateSetup() {
        app.buttons["Start Free Trial"].tap()
        XCTAssertTrue(app.staticTexts["Set your rate"].waitForExistence(timeout: 3))
    }

    func testSignInWithAppleButtonExists() {
        app.buttons["Start Free Trial"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "Sign in with Apple").firstMatch.waitForExistence(timeout: 3))
    }

    func testSettingsGearVisible() throws {
        // Skip if onboarding is shown (test with a pre-signed-in state in CI via launch arguments)
        guard app.buttons["gearshape"].waitForExistence(timeout: 2) else {
            throw XCTSkip("Settings gear only visible after sign-in")
        }
        app.buttons["gearshape"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
    }
}
