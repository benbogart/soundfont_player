import XCTest
@testable import SoundFontKit

@MainActor
final class IncomingFileTests: XCTestCase {
  private func makeModel() throws -> (PlayerModel, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("incoming-\(UUID().uuidString)")
    let libDir = root.appendingPathComponent("lib"), inbox = root.appendingPathComponent("Documents/Inbox")
    try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let library = SoundFontLibrary(directory: libDir, isShared: false, localDocuments: root.appendingPathComponent("Documents"))
    let config = AudioUnitConfiguration(bundle: Bundle(for: SoundFontAudioUnit.self))
    let unit = try SoundFontAudioUnit(componentDescription: config.componentDescription, configuration: config, library: library)
    return (PlayerModel(audioUnit: unit), inbox)
  }

  func testIncomingFontIsImportedSelectedAndInboxCleaned() throws {
    guard let path = ProcessInfo.processInfo.environment["SF2_TEST_FILE"], !path.isEmpty else {
      throw XCTSkip("Set SF2_TEST_FILE to an .sf2 path")
    }
    let (model, inbox) = try makeModel()
    let incoming = inbox.appendingPathComponent("Incoming.sf2")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: incoming)

    model.handleIncoming([incoming])

    XCTAssertNil(model.errorMessage)
    XCTAssertEqual(model.fonts.map(\.fileName), ["Incoming.sf2"])
    XCTAssertEqual(model.selection?.fileName, "Incoming.sf2")
    XCTAssertEqual(model.selection?.presetIndex, model.fonts.first?.presets.first?.index)
    XCTAssertEqual(model.selectedFontID, model.fonts.first?.id)
    XCTAssertFalse(FileManager.default.fileExists(atPath: incoming.path))
  }

  func testNonSoundFontSetsErrorAndLeavesLibraryUnchanged() throws {
    let (model, inbox) = try makeModel()
    let bogus = inbox.appendingPathComponent("notes.sf2")
    try Data("not a soundfont".utf8).write(to: bogus)

    model.handleIncoming([bogus])

    XCTAssertNotNil(model.errorMessage)
    XCTAssertTrue(model.fonts.isEmpty)
    XCTAssertTrue(model.library.scan().isEmpty)
  }
}
