import XCTest
@testable import SoundFontKit

/// When the library lives in the App Group container, fonts left in a process's own
/// Documents folder (imported before App Groups, or dropped in via Files) move across.
final class LibraryAdoptionTests: XCTestCase {
  private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func testSharedLibraryAdoptsDocumentsFonts() throws {
    let shared = try tempDir(), documents = try tempDir()
    try Data("one".utf8).write(to: documents.appendingPathComponent("A.sf2"))
    try Data("two".utf8).write(to: documents.appendingPathComponent("B.SF2"))
    try Data("skip".utf8).write(to: documents.appendingPathComponent("notes.txt"))

    let library = SoundFontLibrary(directory: shared, isShared: true, localDocuments: documents)

    let names = try FileManager.default.contentsOfDirectory(atPath: shared.path).sorted()
    XCTAssertEqual(names, ["A.sf2", "B.SF2"])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), ["notes.txt"])
    XCTAssertTrue(library.isShared)
  }

  func testIdenticalFileIsDroppedAndClashGetsSuffix() throws {
    let shared = try tempDir(), documents = try tempDir()
    try Data("same".utf8).write(to: shared.appendingPathComponent("A.sf2"))
    try Data("same".utf8).write(to: documents.appendingPathComponent("A.sf2"))
    try Data("other".utf8).write(to: shared.appendingPathComponent("B.sf2"))
    try Data("different".utf8).write(to: documents.appendingPathComponent("B.sf2"))

    _ = SoundFontLibrary(directory: shared, isShared: true, localDocuments: documents)

    let names = try FileManager.default.contentsOfDirectory(atPath: shared.path).sorted()
    XCTAssertEqual(names, ["A.sf2", "B 2.sf2", "B.sf2"])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), [])
  }

  func testUnsharedLibraryLeavesDocumentsAlone() throws {
    let documents = try tempDir()
    try Data("one".utf8).write(to: documents.appendingPathComponent("A.sf2"))
    let library = SoundFontLibrary(directory: documents, isShared: false, localDocuments: documents)
    XCTAssertEqual(library.adoptLocalFonts(), [])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), ["A.sf2"])
  }
}
