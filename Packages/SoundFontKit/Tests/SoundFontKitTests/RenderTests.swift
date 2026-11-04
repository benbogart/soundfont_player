import AVFoundation
import XCTest
@testable import SoundFontKit

/// End-to-end: instantiate the audio unit in-process, load a real SF2, play a note,
/// render offline and check that audio came out. Needs a SoundFont on disk; pass its
/// path with `TEST_RUNNER_SF2_TEST_FILE=/path/to/font.sf2 xcodebuild test` (or set
/// SF2_TEST_FILE in the scheme). Skips when none is given.
final class RenderTests: XCTestCase {

  private func testFontURL() throws -> URL {
    guard let path = ProcessInfo.processInfo.environment["SF2_TEST_FILE"], !path.isEmpty else {
      throw XCTSkip("Set SF2_TEST_FILE to an .sf2 path to run render tests")
    }
    return URL(fileURLWithPath: path)
  }

  private func makeUnit() throws -> SoundFontAudioUnit {
    let config = AudioUnitConfiguration(bundle: Bundle(for: SoundFontAudioUnit.self))
    let library = SoundFontLibrary(appGroupIdentifier: nil)
    return try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: library)
  }

  func testReadsPresetsFromRealFile() throws {
    let font = try SoundFontFile.read(url: try testFontURL())
    XCTAssertGreaterThan(font.presets.count, 0)
    XCTAssertFalse(font.displayName.isEmpty)
    // Sorted by bank then program.
    let keys = font.presets.map { $0.bank * 1_000 + $0.program }
    XCTAssertEqual(keys, keys.sorted())
  }

  func testRendersAudioForANote() throws {
    let url = try testFontURL()
    let font = try SoundFontFile.read(url: url)
    let preset = try XCTUnwrap(font.preset(bank: 0, program: 0) ?? font.presets.first)

    let unit = try makeUnit()
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    try unit.outputBusses[0].setFormat(format)
    unit.maximumFramesToRender = 512

    // Not rendering yet: this takes the synchronous load path.
    try unit.load(font: font, preset: preset)
    XCTAssertEqual(unit.selection?.presetIndex, preset.index)
    XCTAssertEqual(unit.audioUnitShortName, preset.name)

    try unit.allocateRenderResources()
    defer { unit.deallocateRenderResources() }

    // internalRenderBlock (not renderBlock) is the one that accepts realtime MIDI events.
    let render = unit.internalRenderBlock
    let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
    var timestamp = AudioTimeStamp()
    timestamp.mFlags = .sampleTimeValid

    func renderOnce(events: UnsafePointer<AURenderEvent>?) -> Float {
      output.frameLength = 512
      var flags: UInt32 = 0
      let status = render(&flags, &timestamp, 512, 0, output.mutableAudioBufferList, events, nil)
      XCTAssertEqual(status, noErr)
      timestamp.mSampleTime += 512
      let samples = UnsafeBufferPointer(start: output.floatChannelData![0], count: 512)
      return samples.reduce(0) { max($0, abs($1)) }
    }

    // Silence before any note.
    XCTAssertEqual(renderOnce(events: nil), 0, accuracy: 1e-6, "no note yet, output must be silent")

    // Note on, delivered as a realtime MIDI event at the start of the next buffer.
    var noteOn = AURenderEvent()
    noteOn.MIDI.next = nil
    noteOn.MIDI.eventSampleTime = AUEventSampleTime(timestamp.mSampleTime)
    noteOn.MIDI.eventType = .MIDI
    noteOn.MIDI.length = 3
    noteOn.MIDI.cable = 0
    noteOn.MIDI.data = (0x90, 60, 100)

    var peak: Float = 0
    withUnsafePointer(to: &noteOn) { ptr in peak = renderOnce(events: ptr) }
    for _ in 0..<8 { peak = max(peak, renderOnce(events: nil)) }
    XCTAssertGreaterThan(peak, 0.001, "a note-on must produce audible samples")
    XCTAssertLessThanOrEqual(peak, 1.5, "output should be in a sane range")
    XCTAssertGreaterThan(unit.activeVoiceCount, 0)
  }

  func testFullStateRoundTripRestoresSelection() throws {
    let url = try testFontURL()
    let library = SoundFontLibrary(appGroupIdentifier: nil)
    let imported = try library.importFont(from: url)
    defer { try? library.delete(imported) }
    let preset = try XCTUnwrap(imported.presets.last)

    let config = AudioUnitConfiguration(bundle: Bundle(for: SoundFontAudioUnit.self))
    let first = try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: library)
    try first.load(font: imported, preset: preset)
    let saved = try XCTUnwrap(first.fullState)

    let second = try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: library)
    let restored = expectation(description: "restored")
    second.selectionRestored = { _ in restored.fulfill() }
    second.fullState = saved
    wait(for: [restored], timeout: 5)
    XCTAssertEqual(second.selection, first.selection)
    XCTAssertEqual(second.activePresetName, preset.name)
  }
}
