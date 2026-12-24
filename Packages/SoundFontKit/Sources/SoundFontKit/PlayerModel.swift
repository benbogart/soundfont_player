import AudioToolbox
import Combine
import Foundation
import os

/// Main-thread view model shared by the app UI and the extension UI.
@MainActor
public final class PlayerModel: ObservableObject {
  public let audioUnit: SoundFontAudioUnit
  public var library: SoundFontLibrary { audioUnit.library }

  @Published public private(set) var fonts: [SoundFontFile] = []
  @Published public private(set) var selection: FontSelection?
  @Published public var selectedFontID: SoundFontFile.ID?
  @Published public var errorMessage: String?
  /// Set when the host restored a font that is not in this library.
  @Published public private(set) var missingSelection: FontSelection?
  @Published public private(set) var activeVoices: Int = 0

  /// Effect settings, kept in sync with the parameter tree (including host automation).
  @Published public private(set) var effects = EffectsSettings()
  private var observerToken: AUParameterObserverToken?

  private var voiceTimer: AnyCancellable?
  private let log = Logger(subsystem: "com.benbogart.soundfontplayer", category: "PlayerModel")

  public init(audioUnit: SoundFontAudioUnit) {
    self.audioUnit = audioUnit
    self.selection = audioUnit.selection
    self.selectedFontID = audioUnit.selection?.fileName

    audioUnit.selectionRestored = { [weak self] restored in
      Task { @MainActor in
        self?.selection = restored
        self?.selectedFontID = restored.fileName
        self?.missingSelection = nil
      }
    }
    audioUnit.selectionMissing = { [weak self] missing in
      Task { @MainActor in self?.missingSelection = missing }
    }

    if let tree = audioUnit.parameterTree {
      readEffects()
      observerToken = tree.token(byAddingParameterObserver: { [weak self] address, _ in
        guard address >= EffectsParameter.baseAddress else { return }
        DispatchQueue.main.async { self?.readEffects() }
      })
    }

    refresh()
    voiceTimer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect().sink { [weak self] _ in
      guard let self else { return }
      let count = self.audioUnit.activeVoiceCount
      if count != self.activeVoices { self.activeVoices = count }
    }
  }

  private func readEffects() {
    guard let tree = audioUnit.parameterTree else { return }
    var s = EffectsSettings()
    for p in EffectsParameter.allCases {
      if let v = tree.parameter(withAddress: p.address)?.value { s[p] = v }
    }
    if s != effects { effects = s }
  }

  /// Set an effect parameter through the tree (so host and saved state see it).
  public func set(_ parameter: EffectsParameter, to value: Float) {
    guard let param = audioUnit.parameterTree?.parameter(withAddress: parameter.address) else { return }
    param.setValue(value, originator: observerToken)
    effects[parameter] = param.value
  }

  public var selectedFont: SoundFontFile? {
    fonts.first { $0.id == selectedFontID }
  }

  public var selectedPreset: PresetInfo? {
    guard let selection, let font = fonts.first(where: { $0.fileName == selection.fileName }) else { return nil }
    return font.preset(at: selection.presetIndex)
  }

  /// Rescan the library directory.
  public func refresh() {
    fonts = library.scan()
    // Make sound out of the box: with nothing chosen yet, load the first preset of the first
    // font. The host may restore a song's choice on its own thread at any moment (the scan
    // above is slow), so only the audio unit can decide whether anything is chosen; our
    // `selection` may be out of date.
    if let first = fonts.first, let preset = first.presets.first {
      do {
        try audioUnit.loadDefault(font: first, preset: preset)
      } catch {
        errorMessage = error.localizedDescription
      }
    }
    if selection != audioUnit.selection {
      selection = audioUnit.selection
      selectedFontID = selection?.fileName
    }
    if selectedFontID == nil { selectedFontID = fonts.first?.id }
    if let missing = missingSelection, fonts.contains(where: { $0.fileName == missing.fileName }) {
      // The file showed up (user imported it); finish the restore.
      if let font = fonts.first(where: { $0.fileName == missing.fileName }), let preset = font.preset(at: missing.presetIndex) {
        select(font: font, preset: preset)
      }
      missingSelection = nil
    }
  }

  public func select(font: SoundFontFile, preset: PresetInfo) {
    do {
      try audioUnit.load(font: font, preset: preset)
      selection = audioUnit.selection
      selectedFontID = font.id
      errorMessage = nil
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  /// Load a font and its first preset.
  public func select(font: SoundFontFile) {
    selectedFontID = font.id
    if let first = font.presets.first { select(font: font, preset: first) }
  }

  public func importFonts(from urls: [URL]) {
    var imported: SoundFontFile?
    for url in urls {
      do {
        imported = try library.importFont(from: url)
      } catch {
        errorMessage = error.localizedDescription
        log.error("import failed: \(error.localizedDescription, privacy: .public)")
      }
    }
    refresh()
    if let imported, selection == nil { select(font: imported) }
    else if let imported { selectedFontID = imported.id }
  }

  /// Handle files delivered by the system (Open in, share sheet, AirDrop, drag and drop):
  /// import each into the library, select the last one's first preset, and remove the
  /// copy iOS left in Documents/Inbox.
  public func handleIncoming(_ urls: [URL]) {
    var lastImported: SoundFontFile?
    var failure: String?
    for url in urls {
      do {
        lastImported = try library.importFont(from: url)
        if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
      } catch {
        failure = error.localizedDescription
        log.error("incoming import failed: \(error.localizedDescription, privacy: .public)")
      }
    }
    refresh()
    if let lastImported, let font = fonts.first(where: { $0.fileName == lastImported.fileName }) {
      select(font: font)  // clears errorMessage on success
    }
    if let failure { errorMessage = failure }
  }

  public func delete(font: SoundFontFile) {
    do {
      try library.delete(font)
      if selection?.fileName == font.fileName { audioUnit.allSoundOff() }
      refresh()
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  public func noteOn(_ note: UInt8, velocity: UInt8 = 100) { audioUnit.noteOn(note, velocity: velocity) }
  public func noteOff(_ note: UInt8) { audioUnit.noteOff(note) }
  public func allNotesOff() { audioUnit.allNotesOff() }
}
