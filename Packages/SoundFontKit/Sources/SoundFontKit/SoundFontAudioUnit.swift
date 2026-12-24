import AVFoundation
import AudioToolbox
import CoreAudioKit
import Engine
import Foundation
import SoundFontDSP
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

  /// Current font + preset. The host restores it from its own thread while the UI reads it on main.
  public var selection: FontSelection? {
    loadLock.lock()
    defer { loadLock.unlock() }
    return lockedSelection
  }
  private var lockedSelection: FontSelection?
  /// Held across "change the engine's sound and record it", so the two always agree and
  /// `loadDefault` cannot slip in over a host restore. Also held while rendering starts and
  /// stops, which changes how a load reaches the engine. Never held while notifying anyone:
  /// observers may read `selection` from another thread.
  private let loadLock = NSLock()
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

  /// Chorus + reverb kernel applied to the engine's send busses. One instance, never copied;
  /// the render block reaches it through an unowned reference to this unit.
  private var effects = SoundFontDSP.SendEffects()
  private var effectsValues = EffectsSettings()
  /// Exposed for tests: the values the effects kernel was last given.
  var currentEffectsSettings: EffectsSettings { effectsValues }

  private var shortName: String = "SF2"

  /// Parameter values captured right after the tree is created, before any host change.
  /// AUParameter has no default property, so this snapshot is what "default" means.
  private var parameterDefaults: [AUParameterAddress: AUValue] = [:]

  /// fullState key holding `[String: NSNumber]` (address as decimal string -> value).
  /// Only parameters whose value differs from the default are stored, to keep state small.
  static let parametersStateKey = "com.benbogart.sfp.parameters"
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

    parameterTree = makeCombinedTree()
    for p in parameterTree?.allParameters ?? [] { parameterDefaults[p.address] = p.value }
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

    try startRendering(format)
    // Now that the MIDI scheduling block exists, open the SF2 send levels to match the mixes.
    sendEffectSendControllers(force: true)

    // A selection restored by the host before the render thread existed was loaded
    // directly; nothing to do. One set while rendering was sent as SysEx. Either way
    // the engine already has it.
  }

  /// Holds `loadLock`: a load picks its route by whether we are rendering, and the host may
  /// start us from its own thread while the UI is loading the default sound.
  private func startRendering(_ format: AVAudioFormat) throws {
    loadLock.lock()
    defer { loadLock.unlock() }

    // The engine always mixes into three busses (dry, chorus send, reverb send) and
    // indexes busses 1 and 2 unconditionally, so configure all three even though we
    // only expose the dry one. Scratch buffers receive the sends.
    guard engine.setRenderingFormat(3, format, maximumFramesToRender) else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
    }
    effects.setup(format.sampleRate, Int32(maximumFramesToRender))
    effects.reset()
    pushEffectsValues()
    chorusSendBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender)
    reverbSendBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender)
    guard chorusSendBuffer != nil, reverbSendBuffer != nil else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudio_MemFullError))
    }

    try super.allocateRenderResources()
  }

  public override func deallocateRenderResources() {
    loadLock.lock()
    defer { loadLock.unlock() }
    super.deallocateRenderResources()
    chorusSendBuffer = nil
    reverbSendBuffer = nil
  }

  public override func reset() {
    super.reset()
    effects.reset()
  }

  public override var internalRenderBlock: AUInternalRenderBlock {
    // The wrapper asserts its engine pointer is non-null, so the block is never nil in practice.
    let render = engine.getRenderBlock()!
    // Capturing the AudioBufferList pointers (not the Swift objects) keeps the block ARC-free.
    let chorus = chorusSendBuffer?.mutableAudioBufferList
    let reverb = reverbSendBuffer?.mutableAudioBufferList
    let bytesPerFrame = UInt32(MemoryLayout<Float>.size)
    // No retain/release on the render thread; the host keeps the unit alive while rendering.
    unowned(unsafe) let unit = self

    return { actionFlags, timestamp, frameCount, outputBusNumber, outputData, realtimeEventListHead, pullInputBlock in
      Self.rescalePitchBends(realtimeEventListHead)
      if let chorus, let reverb {
        // Order matters: the engine writes send samples into whatever buffers busses 1 and 2
        // were most recently pointed at, during the bus-0 render.
        let byteCount = frameCount * bytesPerFrame
        let chorusBuffers = UnsafeMutableAudioBufferListPointer(chorus)
        for i in 0..<chorusBuffers.count { chorusBuffers[i].mDataByteSize = byteCount }
        let reverbBuffers = UnsafeMutableAudioBufferListPointer(reverb)
        for i in 0..<reverbBuffers.count { reverbBuffers[i].mDataByteSize = byteCount }
        _ = render(actionFlags, timestamp, frameCount, 1, chorus, nil, nil)
        _ = render(actionFlags, timestamp, frameCount, 2, reverb, nil, nil)
        let status = render(actionFlags, timestamp, frameCount, 0, outputData, realtimeEventListHead, nil)
        // The send busses are only valid after the bus-0 render, so effects run last and
        // add their wet signal into the dry output.
        if status == noErr, chorusBuffers.count == 2, reverbBuffers.count == 2 {
          let out = UnsafeMutableAudioBufferListPointer(outputData)
          if out.count == 2,
             let cl = chorusBuffers[0].mData, let cr = chorusBuffers[1].mData,
             let rl = reverbBuffers[0].mData, let rr = reverbBuffers[1].mData,
             let ol = out[0].mData, let or = out[1].mData {
            unit.effects.process(UnsafePointer(cl.assumingMemoryBound(to: Float.self)),
                                 UnsafePointer(cr.assumingMemoryBound(to: Float.self)),
                                 UnsafePointer(rl.assumingMemoryBound(to: Float.self)),
                                 UnsafePointer(rr.assumingMemoryBound(to: Float.self)),
                                 ol.assumingMemoryBound(to: Float.self),
                                 or.assumingMemoryBound(to: Float.self),
                                 Int32(frameCount))
          }
        }
        return status
      }
      return render(actionFlags, timestamp, frameCount, 0, outputData, realtimeEventListHead, nil)
    }
  }

  /// SF2Lib (through 8.14.5, and main as of 2026-11) keeps the pitch wheel as a 13-bit value,
  /// 0...8191 with 4096 at rest, but feeds it the raw 14-bit MIDI value (0...16383, 8192 at rest)
  /// and clamps. So the wheel's upper half all reads as "full up", and the centre message a host
  /// sends when the wheel is released left every note two semitones sharp until the engine was
  /// reset. Halving the value in place, before the engine reads the event, restores the mapping.
  ///
  /// Runs on the render thread: no allocation, no locks. The list is nominally const, but it is
  /// AUAudioUnit's own per-cycle copy of the scheduled events and each event is handed to exactly
  /// one render cycle, so a rewrite is seen once. `testPitchBendIsCentredAt8192` fails if the
  /// engine is ever fixed upstream, which is the cue to delete this.
  @inline(__always)
  static func rescalePitchBends(_ head: UnsafePointer<AURenderEvent>?) {
    var next = head
    while let event = next {
      if event.pointee.head.eventType == .MIDI,
         event.pointee.MIDI.length == 3,
         event.pointee.MIDI.data.0 & 0xF0 == 0xE0 {
        let midi = UnsafeMutablePointer(mutating: event)
        let bend = (UInt16(midi.pointee.MIDI.data.2 & 0x7F) << 7 | UInt16(midi.pointee.MIDI.data.1 & 0x7F)) >> 1
        midi.pointee.MIDI.data.1 = UInt8(bend & 0x7F)
        midi.pointee.MIDI.data.2 = UInt8(bend >> 7)
      }
      next = UnsafePointer(event.pointee.head.next)
    }
  }

  // MARK: Effects parameters

  /// Combined tree: the engine's parameters (re-parented as is) plus an
  /// "Effects" group (addresses >= 2000) driving `effects`.
  private func makeCombinedTree() -> AUParameterTree {
    let engineTree = engine.getParameterTree()!
    // The SDK declares these block properties non-nullable, so Swift cannot see when the
    // engine left one unset (it sets only the observer and provider) and a plain optional
    // binding does not catch it; calling the null block segfaults. GarageBand asks every
    // parameter for its display string on load, which is how this surfaced. Key-value
    // coding returns a real nil, so probe through that before capturing.
    func block<T>(_ key: String, _ value: T) -> T? { engineTree.value(forKey: key) == nil ? nil : value }
    let engineObserver = block("implementorValueObserver", engineTree.implementorValueObserver)
    let engineProvider = block("implementorValueProvider", engineTree.implementorValueProvider)
    let engineString = block("implementorStringFromValueCallback", engineTree.implementorStringFromValueCallback)

    let effectGroup = AUParameterTree.createGroup(
      withIdentifier: "effects", name: "Effects",
      children: EffectsParameter.allCases.map { $0.makeParameter() })
    // The engine's own parameters occupy addresses 0..~1011, so effects start at 2000.
    // Engine nodes are re-parented as is; the engine's callbacks are captured above and forwarded.
    let tree = AUParameterTree.createTree(withChildren: engineTree.children + [effectGroup])

    tree.implementorValueObserver = { [weak self] param, value in
      if param.address >= EffectsParameter.baseAddress {
        self?.setEffectsValue(address: param.address, value: value)
      } else {
        engineObserver?(param, value)
      }
    }
    // Only install a provider if the engine had one; otherwise AudioToolbox serves cached
    // values itself. Never return `param.value` from inside a provider: that recurses.
    if let engineProvider {
      tree.implementorValueProvider = { [weak self] param in
        if param.address >= EffectsParameter.baseAddress {
          return self?.effectsValue(address: param.address) ?? 0
        }
        return engineProvider(param)
      }
    }
    tree.implementorStringFromValueCallback = { param, valuePtr in
      let v = valuePtr?.pointee ?? param.value
      if param.address < EffectsParameter.baseAddress, let engineString {
        return engineString(param, valuePtr)
      }
      switch param.unit {
      case .hertz: return String(format: "%.2f Hz", v)
      case .milliseconds: return String(format: "%.1f ms", v)
      default: return String(format: "%.2f", v)
      }
    }
    return tree
  }

  private func setEffectsValue(address: AUParameterAddress, value: AUValue) {
    guard let p = EffectsParameter(rawValue: address) else { return }
    switch p {
    case .reverbMix: effectsValues.reverbMix = value; sendEffectSendControllers(force: false)
    case .reverbRoomSize: effectsValues.reverbRoomSize = value
    case .reverbDamping: effectsValues.reverbDamping = value
    case .chorusMix: effectsValues.chorusMix = value; sendEffectSendControllers(force: false)
    case .chorusRate: effectsValues.chorusRate = value
    case .chorusDepth: effectsValues.chorusDepth = value
    }
    pushEffectsValues()
  }

  private func effectsValue(address: AUParameterAddress) -> AUValue {
    guard let p = EffectsParameter(rawValue: address) else { return 0 }
    switch p {
    case .reverbMix: return effectsValues.reverbMix
    case .reverbRoomSize: return effectsValues.reverbRoomSize
    case .reverbDamping: return effectsValues.reverbDamping
    case .chorusMix: return effectsValues.chorusMix
    case .chorusRate: return effectsValues.chorusRate
    case .chorusDepth: return effectsValues.chorusDepth
    }
  }

  /// Last CC91/CC93 values sent (-1 = never). The SF2 default modulators map CC91 to
  /// reverbEffectSend and CC93 to chorusEffectSend, so the mixes also open the per-preset sends,
  /// which most fonts leave at 0. Sent only when a mix changes or on (re)allocation, never
  /// continuously, so a host's own CC91/93 is not fought. SF2Lib keeps one channel state that
  /// survives preset loads (only CC121/SysEx reset clears it), so no resend after a load.
  private var sentReverbCC = -1
  private var sentChorusCC = -1

  private func sendEffectSendControllers(force: Bool) {
    guard renderResourcesAllocated else { return }
    let reverb = Int(max(0, min(1, effectsValues.reverbMix)) * 127)
    let chorus = Int(max(0, min(1, effectsValues.chorusMix)) * 127)
    if force || reverb != sentReverbCC {
      for ch in 0..<16 { sendMIDI([0xB0 | UInt8(ch), 91, UInt8(reverb)]) }
      sentReverbCC = reverb
    }
    if force || chorus != sentChorusCC {
      for ch in 0..<16 { sendMIDI([0xB0 | UInt8(ch), 93, UInt8(chorus)]) }
      sentChorusCC = chorus
    }
  }

  private func pushEffectsValues() {
    let v = effectsValues
    effects.setReverb(v.reverbRoomSize, v.reverbDamping, 1.0, v.reverbMix)
    effects.setChorus(v.chorusRate, v.chorusDepth, v.chorusMix)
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

  /// Make `preset` in `font` the active sound, as chosen by the user. Safe to call at any time.
  public func load(font: SoundFontFile, preset: PresetInfo) throws {
    try load(selection: FontSelection(font: font, preset: preset), url: font.url)
  }

  /// Load a starting sound, unless the user or the host has already chosen one.
  public func loadDefault(font: SoundFontFile, preset: PresetInfo) throws {
    try load(selection: FontSelection(font: font, preset: preset), url: font.url, onlyIfUnset: true)
  }

  private func load(selection: FontSelection, url: URL, onlyIfUnset: Bool = false) throws {
    do {
      loadLock.lock()
      defer { loadLock.unlock() }
      if onlyIfUnset, lockedSelection != nil { return }
      try loadIntoEngine(selection, url: url)
      lockedSelection = selection
    }
    announce(selection)
  }

  private func loadIntoEngine(_ selection: FontSelection, url: URL) throws {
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
  }

  /// Keep a restored choice that could not be loaded, so saving the song again does not lose it.
  private func remember(_ selection: FontSelection) {
    loadLock.lock()
    defer { loadLock.unlock() }
    lockedSelection = selection
  }

  private func announce(_ selection: FontSelection) {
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
      var changed: [String: NSNumber] = [:]
      for p in parameterTree?.allParameters ?? [] where p.value != parameterDefaults[p.address] {
        changed[String(p.address)] = NSNumber(value: p.value)
      }
      if !changed.isEmpty { state[Self.parametersStateKey] = changed }
      return state
    }
    set {
      guard let newValue else { return }
      // Deliberately not forwarding to super: AUAudioUnit's setter rejects dictionaries
      // it did not produce and raises an Objective-C exception, which Swift cannot catch.
      // Font/preset and our parameters key are restored by hand instead.
      if let restored = FontSelection(fullState: newValue), restored != selection {
        restore(restored)
      }
      // After the load is requested, since loading a preset may reset generator state.
      applyParameters(from: newValue)
    }
  }

  private func applyParameters(from state: [String: Any]) {
    guard let saved = state[Self.parametersStateKey] as? [String: Any], let tree = parameterTree else { return }
    for (key, raw) in saved {
      guard let address = AUParameterAddress(key), let number = raw as? NSNumber,
            let param = tree.parameter(withAddress: address) else { continue }
      param.value = number.floatValue
    }
  }

  private func restore(_ restored: FontSelection) {
    guard let url = library.url(forFileName: restored.fileName) else {
      log.error("restore: \(restored.fileName, privacy: .public) missing from library")
      remember(restored)
      selectionMissing?(restored)
      return
    }
    do {
      try load(selection: restored, url: url)
      selectionRestored?(restored)
    } catch {
      log.error("restore failed: \(error.localizedDescription, privacy: .public)")
      remember(restored)
      selectionMissing?(restored)
    }
  }
}
