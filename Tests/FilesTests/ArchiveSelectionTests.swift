import Foundation
import XCTest
import Files

final class ArchiveSelectionTests: XCTestCase {
    func testCopyFromNestedFolderKeepsSelectedTreesAndUsesConflictHistory() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        let tree = source.appendingPathComponent("tree", isDirectory: true)
        let destination = root.appendingPathComponent("output", isDirectory: true)
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let data = Data("archive".utf8)
        try data.write(to: tree.appendingPathComponent("nested.txt"))
        try data.write(to: source.appendingPathComponent("keep.txt"))
        try data.write(to: source.appendingPathComponent("ignore.txt"))
        let existing = destination.appendingPathComponent("keep.txt")
        try Data().write(to: existing)
        let archive = root.appendingPathComponent("data.zip")
        try ArchiveJob(sources: [source], target: archive, format: .zip, level: .normal, password: "test").run()
        let original = try Data(contentsOf: archive)
        let index = try ArchiveIndex(archive)
        let entries = try index.entries(at: archive.appendingPathComponent("source"), hidden: true)
            .filter { $0.name != "ignore.txt" }
        let file = try XCTUnwrap(entries.first { $0.name == "keep.txt" })
        XCTAssertTrue(index.needsPassword(for: file))
        let preview = ArchiveSelection(archive: archive, entries: [file])
        let previewURL: URL
        do {
            let temporary = try preview.materialize(in: destination, password: "test")
            previewURL = try XCTUnwrap(temporary.items.first)
            XCTAssertEqual(try Data(contentsOf: previewURL), data)
            withExtendedLifetime(temporary) {}
        }
        XCTAssertFalse(fm.fileExists(atPath: previewURL.path))
        let selection = ArchiveSelection(archive: archive, entries: entries)
        XCTAssertThrowsError(try selection.materialize(in: destination, password: "wrong"))
        let undo = FileUndoLog()
        try await selection.copy(to: destination, password: "test", control: CopyControl(),
                                 resolve: { _, _ in .keepBoth }, undo: undo, progress: { _ in })
        XCTAssertEqual(try Data(contentsOf: existing), Data())
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("keep 2.txt")), data)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("tree/nested.txt")), data)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: destination.path)), ["keep.txt", "keep 2.txt", "tree"])
        XCTAssertEqual(try Data(contentsOf: archive), original)
        XCTAssertEqual(undo.steps.count, 2)
    }
}
