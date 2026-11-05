import AVFoundation
import SoundFontKit
import SwiftUI
import os

/// Runs the same audio unit the extension exposes, in-process, inside an AVAudioEngine.
/// That makes the standalone app a faithful test harness for GarageBand without GarageBand.
@MainActor
final class AudioHost: ObservableObject {
  @Published private(set) var model: PlayerModel?
  @Published private(set) var startupError: String?

  /// Files opened before the model exists (cold launch via Open in). Drained once it does.
  private var pendingImports: [URL] = []

  func receive(_ urls: [URL]) {
    if let model { model.handleIncoming(urls) } else { pendingImports.append(contentsOf: urls) }
  }

  private let engine = AVAudioEngine()
  private var instrument: AVAudioUnit?
  private let log = Logger(subsystem: "com.benbogart.soundfontplayer", category: "AudioHost")

  func start() async {
    guard model == nil, startupError == nil else { return }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setPreferredIOBufferDuration(256.0 / 48_000.0)
      try session.setActive(true)

      let config = AudioUnitConfiguration.shared
      // Register the subclass under a private component description so instantiate builds it
      // in this process. Using the extension's own description returns an out-of-process proxy.
      let description = config.inProcessComponentDescription
      AUAudioUnit.registerSubclass(SoundFontAudioUnit.self, as: description,
                                   name: config.componentName + " (in-process)", version: config.componentVersion)
      let unit = try await AVAudioUnit.instantiate(with: description, options: [])
      guard let au = unit.auAudioUnit as? SoundFontAudioUnit else {
        throw NSError(domain: "SoundFontPlayer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Instantiated audio unit is not SoundFontAudioUnit"])
      }

      engine.attach(unit)
      engine.connect(unit, to: engine.mainMixerNode, format: nil)
      engine.prepare()
      try engine.start()
      instrument = unit

      NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
        Task { @MainActor in self?.restartEngine() }
      }

      let newModel = PlayerModel(audioUnit: au)
      model = newModel
      if !pendingImports.isEmpty {
        newModel.handleIncoming(pendingImports)
        pendingImports.removeAll()
      }
      log.info("audio running at \(session.sampleRate) Hz")
    } catch {
      startupError = error.localizedDescription
      log.error("startup failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func restartEngine() {
    guard !engine.isRunning else { return }
    do { try engine.start() } catch { log.error("restart failed: \(error.localizedDescription, privacy: .public)") }
  }
}
