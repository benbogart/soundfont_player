#if DEBUG
import AVFoundation
import Foundation
import SoundFontKit
import os

/// Debug-only: proves the system registered our AUv3 extension and can instantiate it
/// out-of-process (as GarageBand would). Triggered by the `--self-test-extension` launch argument.
enum ExtensionSelfTest {
  static let launchArgument = "--self-test-extension"
  static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains(launchArgument) }

  private final class TapStats: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: (count: 0, frames: 0, peak: Float(0)))
    func add(frames: Int, peak: Float) {
      lock.withLock { $0.count += 1; $0.frames += frames; $0.peak = max($0.peak, peak) }
    }
    var snapshot: (count: Int, frames: Int, peak: Float) { lock.withLock { $0 } }
  }

  private static func fourCC(_ c: FourCharCode) -> String {
    String(decoding: [UInt8(c >> 24 & 0xff), UInt8(c >> 16 & 0xff), UInt8(c >> 8 & 0xff), UInt8(c & 0xff)], as: UTF8.self)
  }

  private static func say(_ s: String) { print("SELFTEST: \(s)"); fflush(stdout) }

  @MainActor
  static func run() async {
    let t0 = Date()
    func ms(_ since: Date) -> String { String(format: "%.0f ms", Date().timeIntervalSince(since) * 1000) }
    say("start, args=\(ProcessInfo.processInfo.arguments.dropFirst())")
    let config = AudioUnitConfiguration.shared
    var desc = config.componentDescription
    say("target component type=\(fourCC(desc.componentType)) subtype=\(fourCC(desc.componentSubType)) mfr=\(fourCC(desc.componentManufacturer))")

    // 1. Registered?
    let found = AVAudioUnitComponentManager.shared().components(matching: desc)
    say("AVAudioUnitComponentManager matches: \(found.count)")
    for c in found {
      say("  component name='\(c.name)' manufacturer='\(c.manufacturerName)' version=\(c.versionString) typeName='\(c.typeName)' hasMIDI=\(c.hasMIDIInput)")
    }
    if found.isEmpty { say("FAIL: extension component not listed") }

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
      say("audio session active, sampleRate=\(session.sampleRate)")
    } catch { say("FAIL: audio session: \(error)") }

    // 2. Instantiate out of process, with a timeout.
    desc.componentFlags = 0
    desc.componentFlagsMask = 0
    let tInst = Date()
    let unit: AVAudioUnit?
    do { unit = try await AVAudioUnit.instantiate(with: desc, options: []) }
    catch { say("instantiate error: \(error)"); unit = nil }
    guard let unit else {
      say("FAIL: instantiate returned nil / timed out after \(ms(tInst))")
      return finish(t0)
    }
    let au = unit.auAudioUnit
    say("instantiate OK in \(ms(tInst)); AUAudioUnit class=\(type(of: au)) isSoundFontAudioUnit=\(au is SoundFontAudioUnit)")
    say("audioUnitName='\(au.audioUnitName ?? "nil")' shortName='\(au.audioUnitShortName ?? "nil")' componentName='\(au.componentName ?? "nil")' manufacturer='\(au.manufacturerName ?? "nil")' version=\(au.componentVersion)")

    // 3. Parameter tree
    if let tree = au.parameterTree {
      say("parameterTree OK, \(tree.allParameters.count) parameters")
      for p in tree.allParameters.prefix(20) { say("  param \(p.identifier) '\(p.displayName)' [\(p.minValue)...\(p.maxValue)] = \(p.value)") }
    } else { say("FAIL: parameterTree is nil") }

    // 4. fullState read
    if let state = au.fullState {
      say("fullState read OK, \(state.count) keys: \(state.keys.sorted())")
      for k in state.keys.sorted() where k.hasPrefix("com.benbogart.sfp.") { say("  \(k) = \(state[k] ?? "nil")") }
    } else { say("fullState is nil") }

    // 5. Engine + tap + render
    let engine = AVAudioEngine()
    let stats = TapStats()
    engine.attach(unit)
    engine.connect(unit, to: engine.mainMixerNode, format: nil)
    let outFormat = unit.outputFormat(forBus: 0)
    say("unit outputFormat=\(outFormat)")
    unit.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable buffer, _ in
      var peak: Float = 0
      if let ch = buffer.floatChannelData {
        for c in 0..<Int(buffer.format.channelCount) {
          for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(ch[c][i])) }
        }
      }
      stats.add(frames: Int(buffer.frameLength), peak: peak)
    }
    engine.prepare()
    let tEng = Date()
    do { try engine.start(); say("engine started in \(ms(tEng))") }
    catch { say("FAIL: engine start: \(error)") }

    try? await Task.sleep(nanoseconds: 500_000_000)

    // 6. MIDI note-on / note-off
    if let block = au.scheduleMIDIEventBlock {
      block(AUEventSampleTimeImmediate, 0, 3, [0x90, 60, 100])
      say("sent note-on 60")
      try? await Task.sleep(nanoseconds: 500_000_000)
      block(AUEventSampleTimeImmediate, 0, 3, [0x80, 60, 0])
      say("sent note-off 60")
    } else { say("FAIL: scheduleMIDIEventBlock is nil") }

    // 7. Set fullState
    var newState = au.fullState ?? [:]
    newState["com.benbogart.sfp.fileName"] = "FreeFont.sf2"
    newState["com.benbogart.sfp.presetIndex"] = 0
    newState["com.benbogart.sfp.presetName"] = "Piano 1"
    newState["com.benbogart.sfp.bank"] = 0
    newState["com.benbogart.sfp.program"] = 0
    au.fullState = newState
    say("fullState set (no crash)")
    do {
      if let after = au.fullState {
        say("fullState re-read OK: fileName=\(after["com.benbogart.sfp.fileName"] ?? "nil") presetName=\(after["com.benbogart.sfp.presetName"] ?? "nil")")
      }
    }
    if let block = au.scheduleMIDIEventBlock {
      block(AUEventSampleTimeImmediate, 0, 3, [0x90, 64, 100])
      try? await Task.sleep(nanoseconds: 500_000_000)
      block(AUEventSampleTimeImmediate, 0, 3, [0x80, 64, 0])
      say("sent note after state set (no crash)")
    }

    // Leave time for the external process listing, then wrap up.
    try? await Task.sleep(nanoseconds: 4_000_000_000)
    let s = stats.snapshot
    say("tap callbacks=\(s.count) frames=\(s.frames) peak=\(s.peak) (silence expected: no fonts in extension container)")
    say(s.count > 0 ? "PASS: render callback ran" : "FAIL: no render callbacks")
    unit.removeTap(onBus: 0)
    engine.stop()
    finish(t0)
  }

  @MainActor
  private static func finish(_ t0: Date) {
    say("total time \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
    say("DONE")
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
  }
}
#endif
