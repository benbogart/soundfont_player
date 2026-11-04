import XCTest
@testable import SoundFontKit

final class FontSelectionTests: XCTestCase {
  func testRoundTripsThroughFullState() {
    let original = FontSelection(fileName: "GeneralUser.sf2", presetIndex: 7, presetName: "Harpsichord", bank: 0, program: 6)
    var state: [String: Any] = ["someHostKey": 1]
    original.write(into: &state)
    XCTAssertEqual(state["someHostKey"] as? Int, 1, "must not clobber host keys")
    XCTAssertEqual(FontSelection(fullState: state), original)
  }

  func testMissingKeysYieldNil() {
    XCTAssertNil(FontSelection(fullState: nil))
    XCTAssertNil(FontSelection(fullState: ["unrelated": "x"]))
  }

  func testFourCharCodes() {
    XCTAssertEqual(FourCharCode(fourCharString: "aumu").fourCharString, "aumu")
    XCTAssertEqual(FourCharCode(fourCharString: "BenB"), 0x42656E42)
    let config = AudioUnitConfiguration(bundle: Bundle(for: SoundFontAudioUnit.self))
    XCTAssertNotEqual(config.componentDescription.componentSubType, config.inProcessComponentDescription.componentSubType)
    XCTAssertEqual(config.inProcessComponentDescription.componentSubType.fourCharString, "SFPi")
  }

  func testLibraryFallsBackToDocumentsWithoutAppGroup() {
    let library = SoundFontLibrary(appGroupIdentifier: nil)
    XCTAssertFalse(library.isShared)
    XCTAssertTrue(FileManager.default.fileExists(atPath: library.directory.path))
  }
}
