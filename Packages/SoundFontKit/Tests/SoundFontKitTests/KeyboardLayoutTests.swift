import XCTest
@testable import SoundFontKit

final class KeyboardLayoutTests: XCTestCase {
  private let layout = KeyboardLayout(baseNote: 48)
  private let size = CGSize(width: 1400, height: 100)  // 14 white keys, 100 pt each

  func testWhiteKeysAlongTheBottom() {
    let expected = [48, 50, 52, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69, 71]
    for (i, note) in expected.enumerated() {
      XCTAssertEqual(layout.note(at: CGPoint(x: CGFloat(i) * 100 + 50, y: 90), in: size), note)
    }
  }

  func testBlackKeysSitBetweenWhiteKeys() {
    // Boundary between C and D (x = 100) in the upper part is C#.
    XCTAssertEqual(layout.note(at: CGPoint(x: 100, y: 10), in: size), 49)
    XCTAssertEqual(layout.note(at: CGPoint(x: 200, y: 10), in: size), 51)
    XCTAssertEqual(layout.note(at: CGPoint(x: 400, y: 10), in: size), 54)
    XCTAssertEqual(layout.note(at: CGPoint(x: 800, y: 10), in: size), 61)
    // No black key between E and F, or below the black keys' height.
    XCTAssertEqual(layout.note(at: CGPoint(x: 299, y: 10), in: size), 52)
    XCTAssertEqual(layout.note(at: CGPoint(x: 301, y: 10), in: size), 53)
    XCTAssertEqual(layout.note(at: CGPoint(x: 100, y: 70), in: size), 50)
  }

  func testPointsOutsideAreNotKeys() {
    XCTAssertNil(layout.note(at: CGPoint(x: -1, y: 50), in: size))
    XCTAssertNil(layout.note(at: CGPoint(x: 1400, y: 50), in: size))
    XCTAssertNil(layout.note(at: CGPoint(x: 50, y: 100), in: size))
    XCTAssertNil(layout.note(at: CGPoint(x: 50, y: 50), in: .zero))
  }

  func testEveryDrawnBlackKeyIsHitAtItsCentre() {
    for octave in 0..<layout.octaves {
      for semitone in KeyboardLayout.blackOffsets.keys {
        let frame = layout.blackKeyFrame(octave: octave, semitone: semitone, in: size)
        XCTAssertEqual(layout.note(at: CGPoint(x: frame.midX, y: frame.midY), in: size), 48 + octave * 12 + semitone)
      }
    }
  }
}
