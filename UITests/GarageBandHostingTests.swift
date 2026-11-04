import XCTest

/// Drives GarageBand on a physical iPad to load the SoundFont Player AUv3.
///
/// Runs only when `GARAGEBAND_UITEST=1` is in the test runner's environment
/// (pass `TEST_RUNNER_GARAGEBAND_UITEST=1` to xcodebuild), because GarageBand
/// is not available on the simulator and the device must have UI Automation
/// enabled and authorised with Touch ID while the run is in flight.
final class GarageBandHostingTests: XCTestCase {
  private func capture(_ app: XCUIApplication, _ name: String) {
    print("=== \(name) ===\n\(app.debugDescription)")
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testLoadPluginInGarageBand() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["GARAGEBAND_UITEST"] == "1",
                      "Set TEST_RUNNER_GARAGEBAND_UITEST=1 and run on a device with GarageBand")
    continueAfterFailure = true
    let app = XCUIApplication(bundleIdentifier: "com.apple.mobilegarageband")
    app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
    sleep(5)
    capture(app, "01-garageband-start")
    // Navigation steps (External > Audio Unit Extensions > SoundFont Player)
    // are filled in from the hierarchy dump above once run on the device.
  }
}
