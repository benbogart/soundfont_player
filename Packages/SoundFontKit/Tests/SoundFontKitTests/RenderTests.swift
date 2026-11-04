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

  /// Plays a 200 ms note, then returns (peak, rms) of the 300 ms that start 300 ms after note-off.
  private func tailEnergy(reverbMix: Float, cc91: UInt8?) throws -> (peak: Float, rms: Float) {
    let font = try SoundFontFile.read(url: try testFontURL())
    let preset = try XCTUnwrap(font.preset(bank: 0, program: 0) ?? font.presets.first)
    let unit = try makeUnit()
    let sr = 44_100.0
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2))
    try unit.outputBusses[0].setFormat(format)
    unit.maximumFramesToRender = 512
    try unit.load(font: font, preset: preset)
    try unit.allocateRenderResources()
    defer { unit.deallocateRenderResources() }

    let tree = try XCTUnwrap(unit.parameterTree)
    try XCTUnwrap(tree.parameter(withAddress: EffectsParameter.reverbMix.address)).value = reverbMix
    try XCTUnwrap(tree.parameter(withAddress: EffectsParameter.chorusMix.address)).value = 0
    XCTAssertEqual(unit.currentEffectsSettings.reverbMix, reverbMix)
    // cc91 == nil: go through the host-facing renderBlock, which delivers events queued by
    // scheduleMIDIEventBlock (what the Mix parameter uses). Otherwise hand-built events.
    let viaHost = cc91 == nil
    let hostRender = unit.renderBlock
    let render = unit.internalRenderBlock
    let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
    var timestamp = AudioTimeStamp()
    timestamp.mFlags = .sampleTimeValid
    var sumSq: Double = 0, count = 0
    var peak: Float = 0

    func block(_ midi: (UInt8, UInt8, UInt8)?, measure: Bool) {
      output.frameLength = 512
      var flags: UInt32 = 0
      var event = AURenderEvent()
      var status: OSStatus = 0
      if viaHost {
        if let midi { _ = unit.sendMIDI([midi.0, midi.1, midi.2]) }
        status = hostRender(&flags, &timestamp, 512, 0, output.mutableAudioBufferList, nil)
      } else if let midi {
        event.MIDI.next = nil
        event.MIDI.eventSampleTime = AUEventSampleTime(timestamp.mSampleTime)
        event.MIDI.eventType = .MIDI
        event.MIDI.length = 3
        event.MIDI.cable = 0
        event.MIDI.data = midi
        status = withUnsafePointer(to: &event) { render(&flags, &timestamp, 512, 0, output.mutableAudioBufferList, $0, nil) }
      } else {
        status = render(&flags, &timestamp, 512, 0, output.mutableAudioBufferList, nil, nil)
      }
      XCTAssertEqual(status, noErr)
      timestamp.mSampleTime += 512
      if measure {
        for ch in 0..<2 {
          for i in 0..<512 {
            let v = output.floatChannelData![ch][i]
            sumSq += Double(v * v); count += 1; peak = max(peak, abs(v))
          }
        }
      }
    }
    let blocksFor = { (seconds: Double) in Int(seconds * sr / 512) }
    if let cc91 { block((0xB0, 91, cc91), measure: false) }
    block((0x90, 60, 100), measure: false)
    for _ in 0..<blocksFor(0.2) { block(nil, measure: false) }
    block((0x80, 60, 0), measure: false)
    for _ in 0..<blocksFor(0.3) { block(nil, measure: false) }
    for _ in 0..<blocksFor(0.3) { block(nil, measure: true) }
    return (peak, Float((sumSq / Double(max(count, 1))).squareRoot()))
  }

  /// Piano 1 has reverb send 0; the SF2 default modulator CC91 -> reverbEffectSend must open it.
  func testCC91OpensReverbSend() throws {
    let dry = try tailEnergy(reverbMix: 1, cc91: 0)
    let wet = try tailEnergy(reverbMix: 1, cc91: 127)
    let off = try tailEnergy(reverbMix: 0, cc91: 127)
    print("REVERB TAIL cc91=0 rms=\(dry.rms) peak=\(dry.peak)  cc91=127 rms=\(wet.rms) peak=\(wet.peak)  mix0 rms=\(off.rms)")
    XCTAssertGreaterThan(wet.rms, dry.rms * 1.5 + 1e-6, "CC91 must open the reverb send")
    XCTAssertLessThan(wet.peak, 4)
    XCTAssertEqual(off.rms, dry.rms, accuracy: dry.rms * 0.05 + 1e-7, "mix 0 leaves no tail")
  }

  /// The Mix parameter itself must open the send (via CC91 scheduled on the unit), no manual CC.
  func testReverbMixParameterOpensSend() throws {
    let off = try tailEnergy(reverbMix: 0, cc91: nil)
    let on = try tailEnergy(reverbMix: 1, cc91: nil)
    print("MIX PARAM TAIL mix0 rms=\(off.rms)  mix1 rms=\(on.rms)")
    XCTAssertGreaterThan(on.rms, off.rms * 1.5 + 1e-6)
  }

  /// Hosts may pass output buffers with null mData; the engine must supply its own, and our
  /// effects pass must then see valid pointers (or cleanly skip).
  func testRendersWithHostNullBuffers() throws {
    let font = try SoundFontFile.read(url: try testFontURL())
    let preset = try XCTUnwrap(font.presets.first)
    let unit = try makeUnit()
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    try unit.outputBusses[0].setFormat(format)
    unit.maximumFramesToRender = 512
    try unit.load(font: font, preset: preset)
    try unit.allocateRenderResources()
    defer { unit.deallocateRenderResources() }
    let raw = AudioBufferList.allocate(maximumBuffers: 2)
    let list = UnsafeMutableAudioBufferListPointer(raw.unsafeMutablePointer)
    defer { free(raw.unsafeMutablePointer) }
    for i in 0..<2 { list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 512 * 4, mData: nil) }
    var timestamp = AudioTimeStamp()
    timestamp.mFlags = .sampleTimeValid
    var flags: UInt32 = 0
    let status = unit.internalRenderBlock(&flags, &timestamp, 512, 0, list.unsafeMutablePointer, nil, nil)
    XCTAssertEqual(status, noErr)
    print("NULL MDATA after render: \(list[0].mData != nil) \(list[1].mData != nil)")
    XCTAssertNotNil(list[0].mData)
    XCTAssertNotNil(list[1].mData)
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
