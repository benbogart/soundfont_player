import AVFoundation
import XCTest
@testable import SoundFontKit

/// Reopening a song: the host sets `fullState` from its own thread while the plugin UI is
/// starting up on main. The UI's "first preset of the first font" default must never win.
@MainActor
final class HostRestoreTests: XCTestCase {
  private func makeUnit(fonts: [String]) throws -> SoundFontAudioUnit {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let library = SoundFontLibrary(directory: root.appendingPathComponent("lib"), isShared: false, localDocuments: root)
    let config = AudioUnitConfiguration(bundle: Bundle(for: SoundFontAudioUnit.self))
    let unit = try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: library)
    try add(fonts, to: library)
    return unit
  }

  private func add(_ names: [String], to library: SoundFontLibrary) throws {
    guard !names.isEmpty else { return }
    guard let path = ProcessInfo.processInfo.environment["SF2_TEST_FILE"], !path.isEmpty else {
      throw XCTSkip("Set SF2_TEST_FILE to an .sf2 path")
    }
    for name in names {
      try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: library.directory.appendingPathComponent(name))
    }
  }

  /// State a song would hold: the last preset of B.sf2, which is not what the default picks.
  private func savedState(_ library: SoundFontLibrary) throws -> (FontSelection, [String: Any]) {
    let font = try XCTUnwrap(library.scan().first { $0.fileName == "B.sf2" })
    let chosen = FontSelection(font: font, preset: try XCTUnwrap(font.presets.last))
    XCTAssertNotEqual(chosen.presetIndex, font.presets.first?.index)
    var state: [String: Any] = [:]
    chosen.write(into: &state)
    return (chosen, state)
  }

  /// The model still believes nothing is selected (its update is queued on main) when it
  /// refreshes. It used to load the first font over the restored one.
  func testRefreshDoesNotOverwriteARestoreTheModelHasNotSeenYet() throws {
    let unit = try makeUnit(fonts: [])
    let model = PlayerModel(audioUnit: unit)
    XCTAssertNil(model.selection)
    try add(["A.sf2", "B.sf2"], to: unit.library)
    let (chosen, state) = try savedState(unit.library)

    unit.fullState = state
    model.refresh()

    XCTAssertEqual(unit.selection, chosen)
    XCTAssertEqual(unit.activePresetName, chosen.presetName)
    XCTAssertEqual(model.selection, chosen)
    XCTAssertEqual(model.selectedFontID, "B.sf2")
    XCTAssertEqual(FontSelection(fullState: unit.fullState), chosen)
  }

  func testRestoreFromAnotherThreadWinsWhereverItLandsDuringStartup() throws {
    let source = try makeUnit(fonts: ["A.sf2", "B.sf2"])
    let (chosen, state) = try savedState(source.library)
    let config = source.configuration
    for step in 0..<20 {
      let unit = try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: source.library)
      let done = expectation(description: "restored \(step)")
      DispatchQueue.global().async {
        usleep(UInt32(step) * 500)
        unit.fullState = state
        done.fulfill()
      }
      let model = PlayerModel(audioUnit: unit)
      wait(for: [done], timeout: 10)
      let synced = expectation(description: "main queue drained")
      Task { @MainActor in synced.fulfill() }
      wait(for: [synced], timeout: 10)
      XCTAssertEqual(unit.selection, chosen, "step \(step)")
      XCTAssertEqual(unit.activePresetName, chosen.presetName, "step \(step)")
      XCTAssertEqual(model.selection, chosen, "step \(step)")
      XCTAssertEqual(model.selectedFontID, "B.sf2", "step \(step)")
    }
  }

  func testDefaultStillLoadsWhenNothingWasRestored() throws {
    let unit = try makeUnit(fonts: ["A.sf2", "B.sf2"])
    let model = PlayerModel(audioUnit: unit)
    XCTAssertEqual(unit.selection?.fileName, "A.sf2")
    XCTAssertEqual(model.selection, unit.selection)
  }

  /// A song whose font is missing keeps its choice, so saving it again does not lose it.
  func testDefaultDoesNotReplaceAMissingFont() throws {
    let unit = try makeUnit(fonts: ["A.sf2"])
    let missing = FontSelection(fileName: "Gone.sf2", presetIndex: 3, presetName: "Gone", bank: 0, program: 3)
    var state: [String: Any] = [:]
    missing.write(into: &state)
    unit.fullState = state
    _ = PlayerModel(audioUnit: unit)
    XCTAssertEqual(FontSelection(fullState: unit.fullState), missing)
  }

  /// Hosts watch this pseudo-property to learn that a song has unsaved changes.
  func testChoosingAPresetTellsTheHostStateChanged() throws {
    let unit = try makeUnit(fonts: ["A.sf2"])
    let model = PlayerModel(audioUnit: unit)
    let font = try XCTUnwrap(model.fonts.first)
    let changed = XCTKVOExpectation(keyPath: "allParameterValues", object: unit)
    model.select(font: font, preset: try XCTUnwrap(font.presets.last))
    wait(for: [changed], timeout: 2)
  }

  /// GarageBand starts rendering on its own thread while the UI loads the default sound.
  /// Wherever the two overlap, the sound must reach the engine, or the track is silent.
  func testLoadOverlappingRenderStartupReachesTheEngine() throws {
    let source = try makeUnit(fonts: ["A.sf2"])
    let config = source.configuration
    let font = try XCTUnwrap(source.library.scan().first), preset = try XCTUnwrap(font.presets.first)
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
    for step in 0..<60 {
      let unit = try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: source.library)
      try unit.outputBusses[0].setFormat(format)
      unit.maximumFramesToRender = 512
      let started = expectation(description: "render resources \(step)")
      DispatchQueue.global(qos: .userInteractive).async {
        usleep(UInt32(step) * 50)
        do { try unit.allocateRenderResources() } catch { XCTFail("\(error)") }
        started.fulfill()
      }
      try unit.loadDefault(font: font, preset: preset)
      wait(for: [started], timeout: 10)
      defer { unit.deallocateRenderResources() }

      // Render as a host would; a load sent to the render thread arrives this way.
      let render = unit.renderBlock
      var timestamp = AudioTimeStamp()
      timestamp.mFlags = .sampleTimeValid
      let deadline = Date().addingTimeInterval(2)
      repeat {
        output.frameLength = 512
        var flags: UInt32 = 0
        XCTAssertEqual(render(&flags, &timestamp, 512, 0, output.mutableAudioBufferList, nil), noErr)
        timestamp.mSampleTime += 512
        usleep(1_000)
      } while unit.activePresetName.isEmpty && Date() < deadline
      XCTAssertEqual(unit.activePresetName, preset.name, "step \(step)")
    }
  }
}
