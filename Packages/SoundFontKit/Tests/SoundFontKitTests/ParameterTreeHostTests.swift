import AudioToolbox
import XCTest
@testable import SoundFontKit

/// Exercises the parameter-tree calls a host makes when it loads the plugin.
/// GarageBand asks every parameter for its display string on load; a nil
/// forwarded callback crashed the extension (2026-11-04).
final class ParameterTreeHostTests: XCTestCase {
  private func makeUnit() throws -> SoundFontAudioUnit {
    let config = AudioUnitConfiguration(bundle: Bundle(for: SoundFontAudioUnit.self))
    let library = SoundFontLibrary(appGroupIdentifier: nil)
    return try SoundFontAudioUnit(componentDescription: config.componentDescription,
                                  configuration: config, library: library)
  }

  func testEveryParameterAnswersHostQueries() throws {
    let unit = try makeUnit()
    let tree = try XCTUnwrap(unit.parameterTree)
    XCTAssertGreaterThan(tree.allParameters.count, 60)
    for param in tree.allParameters {
      let current = param.value
      XCTAssertFalse(param.string(fromValue: nil).isEmpty, "\(param.identifier) string(fromValue:nil)")
      var v = param.minValue
      XCTAssertFalse(param.string(fromValue: &v).isEmpty, "\(param.identifier) string(fromValue:&min)")
      _ = param.value(from: "0.5")
      _ = param.displayName(withLength: 8)
      XCTAssertEqual(param.value, current, "\(param.identifier) value changed by read-only queries")
    }
  }

  func testEffectsParameterStringsCarryUnits() throws {
    let unit = try makeUnit()
    let tree = try XCTUnwrap(unit.parameterTree)
    let rate = try XCTUnwrap(tree.parameter(withAddress: EffectsParameter.chorusRate.rawValue))
    XCTAssertTrue(rate.string(fromValue: nil).hasSuffix("Hz"))
    let depth = try XCTUnwrap(tree.parameter(withAddress: EffectsParameter.chorusDepth.rawValue))
    XCTAssertTrue(depth.string(fromValue: nil).hasSuffix("ms"))
  }
}
