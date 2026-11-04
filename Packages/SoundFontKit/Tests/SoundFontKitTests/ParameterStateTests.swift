import XCTest
@testable import SoundFontKit

final class ParameterStateTests: XCTestCase {
  private func makeUnit() throws -> SoundFontAudioUnit {
    let config = AudioUnitConfiguration(bundle: Bundle(for: SoundFontAudioUnit.self))
    let library = SoundFontLibrary(appGroupIdentifier: nil)
    return try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: library)
  }

  private let key = SoundFontAudioUnit.parametersStateKey

  func testChangedParametersRoundTrip() throws {
    let a = try makeUnit()
    let params = try XCTUnwrap(a.parameterTree?.allParameters)
    XCTAssertGreaterThanOrEqual(params.count, 3)
    let p1 = params[0], p2 = params[1], untouched = params[2]
    let p1New = min(max(p1.value + (p1.maxValue - p1.minValue) * 0.25, p1.minValue), p1.maxValue)
    let p2New = min(max(p2.value + (p2.maxValue - p2.minValue) * 0.25, p2.minValue), p2.maxValue)
    XCTAssertNotEqual(p1New, p1.value)
    XCTAssertNotEqual(p2New, p2.value)
    p1.value = p1New
    p2.value = p2New
    // The engine may quantize what it stores, so compare against the read-back values.
    let p1Stored = p1.value, p2Stored = p2.value

    let state = try XCTUnwrap(a.fullState)
    let saved = try XCTUnwrap(state[key] as? [String: NSNumber])
    XCTAssertEqual(Set(saved.keys), [String(p1.address), String(p2.address)])

    let b = try makeUnit()
    let bParams = try XCTUnwrap(b.parameterTree)
    let untouchedDefault = try XCTUnwrap(bParams.parameter(withAddress: untouched.address)).value
    b.fullState = state
    XCTAssertEqual(try XCTUnwrap(bParams.parameter(withAddress: p1.address)).value, p1Stored, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(bParams.parameter(withAddress: p2.address)).value, p2Stored, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(bParams.parameter(withAddress: untouched.address)).value, untouchedDefault)
  }

  func testDefaultsAreNotSaved() throws {
    XCTAssertNil(try makeUnit().fullState?[key])
  }

  func testStateWithoutParametersKeyLeavesParametersUntouched() throws {
    let unit = try makeUnit()
    let p = try XCTUnwrap(unit.parameterTree?.allParameters.first)
    let newValue = p.value == p.maxValue ? p.minValue : p.maxValue
    p.value = newValue
    unit.fullState = ["someHostKey": 1]
    XCTAssertEqual(p.value, newValue, accuracy: 1e-4)
  }

  func testUnknownAddressesIgnored() throws {
    let unit = try makeUnit()
    unit.fullState = [key: ["999999": NSNumber(value: 1.0), "junk": NSNumber(value: 2.0)]]
  }

  func testEffectsParametersExistWithDefaults() throws {
    let unit = try makeUnit()
    let tree = try XCTUnwrap(unit.parameterTree)
    for p in EffectsParameter.allCases {
      let param = try XCTUnwrap(tree.parameter(withAddress: p.address), "\(p)")
      XCTAssertEqual(param.value, p.defaultValue)
      XCTAssertEqual(param.minValue, p.range.lowerBound)
      XCTAssertEqual(param.maxValue, p.range.upperBound)
    }
    XCTAssertEqual(unit.currentEffectsSettings, EffectsSettings())
    // Engine parameters survived the re-parenting.
    XCTAssertNotNil(tree.parameter(withAddress: 0))
    XCTAssertNil(unit.fullState?[key])
  }

  func testReverbMixSavedAndRestoredIntoEffects() throws {
    let a = try makeUnit()
    try XCTUnwrap(a.parameterTree?.parameter(withAddress: EffectsParameter.reverbMix.address)).value = 0.9
    try XCTUnwrap(a.parameterTree?.parameter(withAddress: EffectsParameter.chorusDepth.address)).value = 7
    XCTAssertEqual(a.currentEffectsSettings.reverbMix, 0.9, accuracy: 1e-5)
    let state = try XCTUnwrap(a.fullState)
    let saved = try XCTUnwrap(state[key] as? [String: NSNumber])
    XCTAssertEqual(Set(saved.keys), [String(EffectsParameter.reverbMix.address), String(EffectsParameter.chorusDepth.address)])

    let b = try makeUnit()
    XCTAssertEqual(b.currentEffectsSettings.reverbMix, EffectsParameter.reverbMix.defaultValue)
    b.fullState = state
    XCTAssertEqual(try XCTUnwrap(b.parameterTree?.parameter(withAddress: EffectsParameter.reverbMix.address)).value, 0.9, accuracy: 1e-5)
    XCTAssertEqual(b.currentEffectsSettings.reverbMix, 0.9, accuracy: 1e-5)
    XCTAssertEqual(b.currentEffectsSettings.chorusDepth, 7, accuracy: 1e-5)
  }
}
