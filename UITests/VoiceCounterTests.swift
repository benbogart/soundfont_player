import XCTest

/// Simulator check: pressing a key on the in-app keyboard must make the
/// active-voice counter in the header go above zero.
final class VoiceCounterTests: XCTestCase {
  func testCounterRisesWhileKeyHeld() throws {
    let app = XCUIApplication()
    app.launch()
    let counter = app.staticTexts["voiceCount"]
    XCTAssertTrue(counter.waitForExistence(timeout: 20), "voice counter not found")
    let key = app.otherElements["Key 60"].exists ? app.otherElements["Key 60"] : app.descendants(matching: .any)["Key 60"]
    XCTAssertTrue(key.waitForExistence(timeout: 10), "Key 60 not found")
    print("VOICE: before=\(counter.value ?? "nil")")
    key.press(forDuration: 1.0)
    var maxSeen = 0
    for _ in 0..<12 {
      let v = Int((counter.value as? String) ?? "") ?? 0
      maxSeen = max(maxSeen, v)
      usleep(100_000)
    }
    print("VOICE: maxAfterRelease=\(maxSeen)")
    XCTAssertGreaterThan(maxSeen, 0, "counter never rose after pressing a key")
  }
}
