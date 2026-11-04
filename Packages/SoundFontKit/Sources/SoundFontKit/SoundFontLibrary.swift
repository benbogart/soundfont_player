import Foundation
import os

/// The on-disk collection of SoundFont files available to this process.
///
/// Storage location, in order of preference:
/// 1. The App Group container (shared by app and extension). Requires the
///    `com.apple.security.application-groups` entitlement, which needs a paid team.
/// 2. This process's own Documents directory. The app and the extension each have
///    their own, so a font imported in one is not visible in the other. The app's
///    Documents folder is exposed to the Files app so users can drop .sf2 files in.
public final class SoundFontLibrary: @unchecked Sendable {
  public let directory: URL
  public let isShared: Bool

  private let log = Logger(subsystem: "com.benbogart.soundfontplayer", category: "Library")

  public init(appGroupIdentifier: String?) {
    let fm = FileManager.default
    if let group = appGroupIdentifier,
       let container = fm.containerURL(forSecurityApplicationGroupIdentifier: group),
       Self.isWritable(container, fm) {
      directory = container.appendingPathComponent("SoundFonts", isDirectory: true)
      isShared = true
    } else {
      directory = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
      isShared = false
    }
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    log.info("library at \(self.directory.path, privacy: .public) shared=\(self.isShared)")
  }

  public convenience init(configuration: AudioUnitConfiguration = .shared) {
    self.init(appGroupIdentifier: configuration.appGroupIdentifier)
  }

  /// Without the entitlement iOS hands back a URL that cannot actually be used; probe it.
  private static func isWritable(_ url: URL, _ fm: FileManager) -> Bool {
    do {
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
      let probe = url.appendingPathComponent(".probe-\(UUID().uuidString)")
      try Data().write(to: probe)
      try fm.removeItem(at: probe)
      return true
    } catch {
      return false
    }
  }

  /// Every parseable .sf2 in the library, sorted by display name.
  public func scan() -> [SoundFontFile] {
    let fm = FileManager.default
    let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
    var fonts: [SoundFontFile] = []
    for url in urls where url.pathExtension.lowercased() == "sf2" {
      do {
        fonts.append(try SoundFontFile.read(url: url))
      } catch {
        log.error("skipping \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }
    return fonts.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
  }

  public func url(forFileName fileName: String) -> URL? {
    let url = directory.appendingPathComponent(fileName)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  public enum ImportError: Error, LocalizedError {
    case accessDenied(URL)
    case notASoundFont(URL)
    public var errorDescription: String? {
      switch self {
      case .accessDenied(let url): return "Could not open \(url.lastPathComponent)."
      case .notASoundFont(let url): return "\(url.lastPathComponent) is not a valid SoundFont 2 file."
      }
    }
  }

  /// Copy a user-picked file into the library. Validates it parses before keeping it.
  /// If a different file with the same name exists, a numeric suffix is appended.
  @discardableResult
  public func importFont(from source: URL) throws -> SoundFontFile {
    let scoped = source.startAccessingSecurityScopedResource()
    defer { if scoped { source.stopAccessingSecurityScopedResource() } }

    let fm = FileManager.default
    var destination = directory.appendingPathComponent(source.lastPathComponent)
    if destination.pathExtension.lowercased() != "sf2" {
      destination = destination.appendingPathExtension("sf2")
    }
    var attempt = 1
    let base = destination.deletingPathExtension().lastPathComponent
    while fm.fileExists(atPath: destination.path), !fm.contentsEqual(atPath: source.path, andPath: destination.path) {
      attempt += 1
      destination = directory.appendingPathComponent("\(base) \(attempt).sf2")
    }

    if !fm.fileExists(atPath: destination.path) {
      var coordinatorError: NSError?
      var copyError: Error?
      NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinatorError) { readable in
        do { try fm.copyItem(at: readable, to: destination) } catch { copyError = error }
      }
      if let coordinatorError { throw coordinatorError }
      if let copyError { throw copyError }
    }

    do {
      return try SoundFontFile.read(url: destination)
    } catch {
      try? fm.removeItem(at: destination)
      throw ImportError.notASoundFont(source)
    }
  }

  public func delete(_ font: SoundFontFile) throws {
    try FileManager.default.removeItem(at: font.url)
  }
}
