import Foundation
import XCTest
@testable import Files

final class BatchRenameTests: XCTestCase {
    func testPreviewPreservesExtensionsAndUsesPanelOrder() throws {
        let entry = Entry(id: URL(fileURLWithPath: "/tmp/Old.JPG"), folder: false, size: nil, modified: nil)
        XCTAssertEqual(BatchRename.Rule.replace("Old", with: "New").name(for: entry, index: 0, count: 2, date: nil), "New.JPG")
        XCTAssertEqual(BatchRename.Rule.number(prefix: "Trip ").name(for: entry, index: 2, count: 101, date: nil), "Trip 003 Old.JPG")
        XCTAssertEqual(BatchRename.Rule.date.name(for: entry, index: 0, count: 1, date: "2025-01-02"), "2025-01-02 Old.JPG")
        let folder = Entry(directory: URL(fileURLWithPath: "/tmp/old.folder"))
        XCTAssertEqual(BatchRename.Rule.replace(".folder", with: "").name(for: folder, index: 0, count: 1, date: nil), "old")
    }

    func testConflictPreventsWholeBatchAndRenameSupportsUndoRedo() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let a = directory.appendingPathComponent("a.txt")
        let b = directory.appendingPathComponent("b.txt")
        let target = directory.appendingPathComponent("new.txt")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        let first = BatchRename.Change(source: a, name: target.lastPathComponent)
        let undo = FileUndoLog()
        XCTAssertThrowsError(try BatchRename.run([first, .init(source: b, name: "new.txt")], undo: undo))
        XCTAssertThrowsError(try BatchRename.run([first, .init(source: b, name: "a.txt")], undo: undo))
        XCTAssertTrue(undo.steps.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: a.path))
        XCTAssertFalse(fm.fileExists(atPath: target.path))

        try BatchRename.run([first, .init(source: b, name: "second.txt")], undo: undo)
        XCTAssertEqual(try Data(contentsOf: target), Data("a".utf8))
        let inverse = try undo.steps.reversed().map { try $0.reverse() }
        XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: b), Data("b".utf8))
        for step in inverse.reversed() { try step.undo() }
        XCTAssertEqual(try Data(contentsOf: target), Data("a".utf8))
        try Data("independent".utf8).write(to: a)
        XCTAssertThrowsError(try undo.steps[0].undo())
        XCTAssertEqual(try Data(contentsOf: a), Data("independent".utf8))
    }
}
