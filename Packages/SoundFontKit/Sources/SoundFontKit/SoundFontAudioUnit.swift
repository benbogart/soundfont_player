import AVFoundation
import AudioToolbox
import CoreAudioKit
import Engine
import Foundation
import os

/// The AUv3 instrument. One stereo output bus, rendered by SF2Lib.
///
/// Threading model, which is the whole game with audio units:
/// - `internalRenderBlock` runs on the host's real-time thread. It must not allocate,
///   lock, or touch Swift reference types. It only calls the engine's Objective-C
///   render block three times (two send busses into scratch, then dry into the host buffer).
/// - Everything that changes what the engine renders (loading a font, picking a preset,
///   note on/off) is sent as MIDI through `scheduleMIDIEventBlock`, which the engine
///   consumes on the render thread at the right sample time. SF2Lib defines a SysEx
///   message for "load this file and use preset N", so even file loading goes that way
///   while rendering. When render resources are not allocated there is no render thread,
///   so loading is done directly instead.
/// - `fullState` is how hosts (GarageBand) save and restore us inside a song.
public final class SoundFontAudioUnit: AUAudioUnit, @unchecked Sendable {

  /// Fires on an arbitrary thread when the host restores state. UI should hop to main.
  public var selectionRestored: ((FontSelection) -> Void)?
  /// Fires when the host restored a selection whose file is not in this process's library.
  public var selectionMissing: ((FontSelection) -> Void)?

  public private(set) var selection: FontSelection?
  public let library: SoundFontLibrary
  public let configuration: AudioUnitConfiguration

  private var engine = SF2Engine()
  private let outputBus: AUAudioUnitBus
  private lazy var outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
  private lazy var inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])

  // Scratch buffers that receive the chorus and reverb send busses from the engine.
  // Kept alive here; raw pointers are handed to the render block.
  private var chorusSendBuffer: AVAudioPCMBuffer?
  private var reverbSendBuffer: AVAudioPCMBuffer?

  private var shortName: String = "SF2"
  private let log = Logger(subsystem: "com.benbogart.soundfontplayer", category: "AudioUnit")

  // MARK: Lifecycle

  /// The initializer AudioToolbox actually calls (via `initWithComponentDescription:options:error:`).
  /// Without this override the inherited Objective-C entry point hits Swift's "unimplemented
  /// initializer" trap, because a Swift subclass with its own designated init does not inherit
  /// the superclass's.
  public override convenience init(componentDescription: AudioComponentDescription,
                                   options: AudioComponentInstantiationOptions = []) throws {
    try self.init(componentDescription: componentDescription, options: options, configuration: .shared, library: nil)
  }

  public init(componentDescription: AudioComponentDescription,
              options: AudioComponentInstantiationOptions = [],
              configuration: AudioUnitConfiguration,
              library: SoundFontLibrary?) throws {
    self.configuration = configuration
    self.library = library ?? SoundFontLibrary(configuration: configuration)

    // The host will tell us the real format in allocateRenderResources; 48k stereo is a placeholder.
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
    }
    outputBus = try AUAudioUnitBus(format: format)
    outputBus.name = "Output"
    engine.create(format.sampleRate, configuration.voiceCount)

    try super.init(componentDescription: componentDescription, options: options)

    parameterTree = engine.getParameterTree()
    maximumFramesToRender = 4096
    log.info("init \(componentDescription.componentSubType.fourCharString, privacy: .public) voices=\(configuration.voiceCount)")
  }

  public override var inputBusses: AUAudioUnitBusArray { inputBusArray }
  public override var outputBusses: AUAudioUnitBusArray { outputBusArray }
  public override var canPerformInput: Bool { false }
  public override var canPerformOutput: Bool { true }
  public override var supportsUserPresets: Bool { true }

  public override func supportedViewConfigurations(_ availableViewConfigurations: [AUAudioUnitViewConfiguration]) -> IndexSet {
    IndexSet(availableViewConfigurations.indices)
  }

  @objc public override dynamic var audioUnitShortName: String? { shortName }

  // MARK: Render resources

  public override func allocateRenderResources() throws {
    let format = outputBus.format
    log.info("allocateRenderResources sr=\(format.sampleRate) ch=\(format.channelCount) maxFrames=\(self.maximumFramesToRender)")

    // The engine always mixes into three busses (dry, chorus send, reverb send) and
    // indexes busses 1 and 2 unconditionally, so configure all three even though we
    // only expose the dry one. Scratch buffers receive the sends.
    guard engine.setRenderingFormat(3, format, maximumFramesToRender) else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
    }
    chorusSendBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender)
    reverbSendBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender)
    guard chorusSendBuffer != nil, reverbSendBuffer != nil else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudio_MemFullError))
    }

    try super.allocateRenderResources()

    // A selection restored by the host before the render thread existed was loaded
    // directly; nothing to do. One set while rendering was sent as SysEx. Either way
    // the engine already has it.
  }

  public override func deallocateRenderResources() {
    super.deallocateRenderResources()
    chorusSendBuffer = nil
    reverbSendBuffer = nil
  }

  public override var internalRenderBlock: AUInternalRenderBlock {
    // The wrapper asserts its engine pointer is non-null, so the block is never nil in practice.
    let render = engine.getRenderBlock()!
    // Capturing the AudioBufferList pointers (not the Swift objects) keeps the block ARC-free.
    let chorus = chorusSendBuffer?.mutableAudioBufferList
    let reverb = reverbSendBuffer?.mutableAudioBufferList
    let bytesPerFrame = UInt32(MemoryLayout<Float>.size)

    return { actionFlags, timestamp, frameCount, outputBusNumber, outputData, realtimeEventListHead, pullInputBlock in
      if let chorus, let reverb {
        // Order matters: the engine writes send samples into whatever buffers busses 1 and 2
        // were most recently pointed at, during the bus-0 render.
        let byteCount = frameCount * bytesPerFrame
        for list in [chorus, reverb] {
          let buffers = UnsafeMutableAudioBufferListPointer(list)
          for i in 0..<buffers.count { buffers[i].mDataByteSize = byteCount }
        }
        _ = render(actionFlags, timestamp, frameCount, 1, chorus, nil, nil)
        _ = render(actionFlags, timestamp, frameCount, 2, reverb, nil, nil)
      }
      return render(actionFlags, timestamp, frameCount, 0, outputData, realtimeEventListHead, nil)
    }
  }

  // MARK: Control

  /// Send raw MIDI 1.0 bytes to the engine on the render thread. Returns false if there is no
  /// scheduling block yet (before the host has initialized us).
  @discardableResult
  public func sendMIDI(_ bytes: [UInt8], at time: AUEventSampleTime = AUEventSampleTimeImmediate) -> Bool {
    guard let block = scheduleMIDIEventBlock else { return false }
    bytes.withUnsafeBufferPointer { ptr in
      block(time, 0, ptr.count, ptr.baseAddress!)
    }
    return true
  }

  public func noteOn(_ note: UInt8, velocity: UInt8 = 100, channel: UInt8 = 0) {
    sendMIDI([0x90 | (channel & 0x0f), note & 0x7f, velocity & 0x7f])
  }

  public func noteOff(_ note: UInt8, channel: UInt8 = 0) {
    sendMIDI([0x80 | (channel & 0x0f), note & 0x7f, 0])
  }

  public func allNotesOff() {
    sendMIDI(Array(SF2Engine.createAllNotesOffPayload()))
  }

  public func allSoundOff() {
    sendMIDI(Array(SF2Engine.createAllSoundOffPayload()))
  }

  public var activeVoiceCount: Int { Int(engine.activeVoiceCount()) }
  public var activePresetName: String { String(engine.activePresetName()) }

  public enum LoadError: Error, LocalizedError {
    case fileMissing(String)
    case engineRejected(String)
    public var errorDescription: String? {
      switch self {
      case .fileMissing(let name): return "\(name) is not in this library."
      case .engineRejected(let name): return "The engine could not load \(name)."
      }
    }
  }

  /// Make `preset` in `font` the active sound. Safe to call at any time.
  public func load(font: SoundFontFile, preset: PresetInfo) throws {
    try load(selection: FontSelection(font: font, preset: preset), url: font.url)
  }

  private func load(selection: FontSelection, url: URL) throws {
    let path = std.string(url.path(percentEncoded: false))
    if renderResourcesAllocated {
      // Rendering: hand the file to the render thread via SysEx. The engine loads the file
      // on its own worker and swaps presets without clicks.
      let payload = Array(SF2Engine.createLoadFileUsePresetPayload(path, selection.presetIndex))
      guard sendMIDI(payload) else { throw LoadError.engineRejected(selection.fileName) }
    } else {
      // Not rendering: load synchronously; nobody else is touching the engine.
      let response = engine.loadFileAndPreset(path, selection.presetIndex)
      guard response == .ok else { throw LoadError.engineRejected(selection.fileName) }
    }
    setSelection(selection)
  }

  private func setSelection(_ selection: FontSelection) {
    self.selection = selection
    willChangeValue(for: \.audioUnitShortName)
    shortName = selection.presetName
    didChangeValue(for: \.audioUnitShortName)

    // Mirror into currentPreset so hosts that display a preset name have one. Negative
    // numbers mark user (non-factory) presets.
    let preset = AUAudioUnitPreset()
    preset.number = -(selection.presetIndex + 1)
    preset.name = selection.presetName
    currentPreset = preset
  }

  // MARK: Host state

  @objc public override dynamic var fullState: [String: Any]? {
    get {
      var state = super.fullState ?? [:]
      selection?.write(into: &state)
      return state
    }
    set {
      guard let newValue else { return }
      // Deliberately not forwarding to super: AUAudioUnit's setter rejects dictionaries
      // it did not produce and raises an Objective-C exception, which Swift cannot catch.
      // The engine's parameter values are therefore not restored yet; the font and preset are.
      guard let restored = FontSelection(fullState: newValue), restored != selection else { return }
      restore(restored)
    }
  }

  private func restore(_ restored: FontSelection) {
    guard let url = library.url(forFileName: restored.fileName) else {
      log.error("restore: \(restored.fileName, privacy: .public) missing from library")
      selection = restored
      selectionMissing?(restored)
      return
    }
    do {
      try load(selection: restored, url: url)
      selectionRestored?(restored)
    } catch {
      log.error("restore failed: \(error.localizedDescription, privacy: .public)")
      selectionMissing?(restored)
    }
  }
}
