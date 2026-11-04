import Engine
import Foundation

/// One preset (bank/program) inside a SoundFont.
public struct PresetInfo: Hashable, Identifiable, Sendable, Codable {
  /// Index within the file's preset list. This is what the engine loads by.
  public let index: Int
  public let name: String
  public let bank: Int
  public let program: Int

  public var id: Int { index }

  /// "000:001 Bright Piano" style label, handy in dense lists.
  public var label: String {
    String(format: "%03d:%03d %@", bank, program, name)
  }
}

/// Metadata for a SoundFont file on disk. Reading this does not load samples,
/// so it is cheap enough to do for every file in the library at launch.
public struct SoundFontFile: Hashable, Identifiable, Sendable {
  public let url: URL
  public let fileName: String
  public let embeddedName: String
  public let author: String
  public let comment: String
  public let copyright: String
  public let presets: [PresetInfo]
  public let byteCount: Int64

  public var id: String { fileName }

  /// What to show in lists: the embedded name when present, else the file name.
  public var displayName: String {
    let trimmed = embeddedName.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? url.deletingPathExtension().lastPathComponent : trimmed
  }

  public enum ReadError: Error, LocalizedError {
    case unreadable(URL)
    public var errorDescription: String? {
      switch self {
      case .unreadable(let url): return "\(url.lastPathComponent) is not a readable SoundFont 2 file."
      }
    }
  }

  /// Parse the header, info chunk and preset list of an SF2 file.
  public static func read(url: URL) throws -> SoundFontFile {
    var info = SF2FileInfo(std.string(url.path(percentEncoded: false)))
    guard info.load() else { throw ReadError.unreadable(url) }

    var presets: [PresetInfo] = []
    presets.reserveCapacity(Int(info.size()))
    for index in 0..<Int(info.size()) {
      let preset = info[index]
      presets.append(PresetInfo(index: index, name: String(preset.name()), bank: Int(preset.bank()), program: Int(preset.program())))
    }
    // SF2 files store presets in arbitrary order; hosts and users expect bank/program order.
    presets.sort { ($0.bank, $0.program, $0.name) < ($1.bank, $1.program, $1.name) }

    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    return SoundFontFile(
      url: url,
      fileName: url.lastPathComponent,
      embeddedName: String(info.embeddedName()),
      author: String(info.embeddedAuthor()),
      comment: String(info.embeddedComment()),
      copyright: String(info.embeddedCopyright()),
      presets: presets,
      byteCount: size
    )
  }

  public func preset(at index: Int) -> PresetInfo? {
    presets.first { $0.index == index }
  }

  public func preset(bank: Int, program: Int) -> PresetInfo? {
    presets.first { $0.bank == bank && $0.program == program }
  }
}
