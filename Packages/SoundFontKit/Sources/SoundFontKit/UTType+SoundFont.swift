import UniformTypeIdentifiers

extension UTType {
  /// SoundFont 2 files. Declared as an imported type in both Info.plists so the picker can filter on it.
  public static let soundFont2 = UTType(importedAs: "com.benbogart.soundfontplayer.sf2", conformingTo: .data)
}
