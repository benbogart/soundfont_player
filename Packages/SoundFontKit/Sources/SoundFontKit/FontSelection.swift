import Foundation

/// The user's choice of font + preset. This is what gets persisted into the AUv3
/// `fullState` so a GarageBand song reopens with the same sound.
public struct FontSelection: Hashable, Codable, Sendable {
  /// File name inside the font library (not a full path: container paths change between launches).
  public var fileName: String
  public var presetIndex: Int
  /// Cached for display when the file is missing, and for bank/program fallback matching.
  public var presetName: String
  public var bank: Int
  public var program: Int

  public init(fileName: String, presetIndex: Int, presetName: String, bank: Int, program: Int) {
    self.fileName = fileName
    self.presetIndex = presetIndex
    self.presetName = presetName
    self.bank = bank
    self.program = program
  }

  public init(font: SoundFontFile, preset: PresetInfo) {
    self.init(fileName: font.fileName, presetIndex: preset.index, presetName: preset.name, bank: preset.bank, program: preset.program)
  }

  // MARK: fullState encoding

  /// Keys are namespaced so they never collide with AUAudioUnit's own fullState entries.
  enum Key {
    static let fileName = "com.benbogart.sfp.fileName"
    static let presetIndex = "com.benbogart.sfp.presetIndex"
    static let presetName = "com.benbogart.sfp.presetName"
    static let bank = "com.benbogart.sfp.bank"
    static let program = "com.benbogart.sfp.program"
    static let all = [fileName, presetIndex, presetName, bank, program]
  }

  /// Merge into a fullState dictionary (property-list types only).
  public func write(into state: inout [String: Any]) {
    state[Key.fileName] = fileName
    state[Key.presetIndex] = presetIndex
    state[Key.presetName] = presetName
    state[Key.bank] = bank
    state[Key.program] = program
  }

  public init?(fullState state: [String: Any]?) {
    guard let state, let fileName = state[Key.fileName] as? String, let presetIndex = state[Key.presetIndex] as? Int else {
      return nil
    }
    self.fileName = fileName
    self.presetIndex = presetIndex
    self.presetName = state[Key.presetName] as? String ?? ""
    self.bank = state[Key.bank] as? Int ?? 0
    self.program = state[Key.program] as? Int ?? 0
  }
}
