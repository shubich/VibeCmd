import Foundation
import XCTest
@testable import Files

final class BatchRenameTests: XCTestCase {
    func testComposeCombinesDateReplacementAndFormatting() {
        let entry = Entry(id: URL(fileURLWithPath: "/tmp/Old.JPG"), folder: false, size: nil, modified: nil)
        let rule = BatchRename.Rule([.text("Trip "), .original, .text(" "), .date],
                                    search: "Trip Old", replacement: "New",
                                    formatting: .init(trimExtraSpaces: true, letterCase: .lower, hyphenateSpaces: true))
        XCTAssertEqual(rule.name(for: entry, index: 0, date: "2025-01-02"), "new-2025-01-02.JPG")
        XCTAssertEqual(rule.name(for: entry, index: 0), "new.JPG")
    }

    func testReplacementCanDeleteTextButDoesNotChangeExtension() {
        let file = Entry(id: URL(fileURLWithPath: "/tmp/old.JPG.JPG"), folder: false, size: nil, modified: nil)
        let rule = BatchRename.Rule([.original], search: ".JPG")
        XCTAssertEqual(rule.name(for: file, index: 0), "old.JPG")
        let folder = Entry(directory: URL(fileURLWithPath: "/tmp/old.folder"))
        XCTAssertEqual(BatchRename.Rule([.original], search: ".folder").name(for: folder, index: 0), "old")
        XCTAssertEqual(BatchRename.Rule([.original], replacement: "New").name(for: file, index: 0), "old.JPG.JPG")
    }

    func testComposeUsesTheOrderOfPartsAndNumbersInPanelOrder() {
        let file = Entry(id: URL(fileURLWithPath: "/tmp/IMG_2048.JPG"), folder: false, size: nil, modified: nil)
        let number = BatchRename.NamePart.number(.init(start: 5, step: 3, digits: 3))
        let rule = BatchRename.Rule([.text("Trip_"), .original, .text("_Edited_"), number])
        XCTAssertEqual(rule.name(for: file, index: 2), "Trip_IMG_2048_Edited_011.JPG")
        let reordered = BatchRename.Rule([.text("Trip_"), number, .text("_Edited_"), .original])
        XCTAssertEqual(reordered.name(for: file, index: 2), "Trip_011_Edited_IMG_2048.JPG")
    }

    func testComposeReplacesOrOmitsOriginalWithoutChangingExtension() {
        let file = Entry(id: URL(fileURLWithPath: "/tmp/IMG_2048.jpg"), folder: false, size: nil, modified: nil)
        let folder = Entry(directory: URL(fileURLWithPath: "/tmp/old.folder"))
        let rule = BatchRename.Rule([.number(.init(start: 99, step: 2, digits: 2)), .text("_Trip")])
        XCTAssertEqual(rule.name(for: folder, index: 1), "101_Trip")

        let numberOnly = BatchRename.Rule([.number(.init(start: 0, step: 1, digits: 2))])
        XCTAssertEqual(numberOnly.name(for: file, index: 0), "00.jpg")
        let withOriginal = BatchRename.Rule([.original, .text("_new")])
        XCTAssertEqual(withOriginal.name(for: folder, index: 0), "old.folder_new")
        let blank = BatchRename.Rule([])
        XCTAssertEqual(blank.name(for: file, index: 0), "")
    }

    func testComposeFormatsAssembledNameWithoutChangingExtension() {
        let file = Entry(id: URL(fileURLWithPath: "/tmp/Моё  фото.JPG"), folder: false, size: nil, modified: nil)
        let parts: [BatchRename.NamePart] = [.text("  Лето "), .original, .text(" \t")]
        let formatted = BatchRename.Rule(parts, formatting: .init(
            trimExtraSpaces: true, letterCase: .lower, hyphenateSpaces: true))
        XCTAssertEqual(formatted.name(for: file, index: 0), "лето-моё-фото.JPG")
        let trimmed = BatchRename.Rule(parts, formatting: .init(trimExtraSpaces: true))
        XCTAssertEqual(trimmed.name(for: file, index: 0), "Лето Моё фото.JPG")
        let hyphenated = BatchRename.Rule([.original], formatting: .init(hyphenateSpaces: true))
        XCTAssertEqual(hyphenated.name(for: file, index: 0), "Моё--фото.JPG")
        let empty = BatchRename.Rule([.text(" \t ")], formatting: .init(trimExtraSpaces: true))
        XCTAssertEqual(empty.name(for: file, index: 0), "")
    }

    func testCaseOnlyRenameDoesNotConflictWithItselfAndSupportsUndoRedo() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Trip.jpg")
        try Data("photo".utf8).write(to: source)
        let file = Entry(id: source, folder: false, size: nil, modified: nil)
        let rule = BatchRename.Rule([.original], formatting: .init(letterCase: .upper))
        let name = rule.name(for: file, index: 0)
        XCTAssertEqual(name, "TRIP.jpg")
        let change = BatchRename.Change(source: source, name: name)
        let undo = FileUndoLog()

        try BatchRename.run([change], undo: undo)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), ["TRIP.jpg"])
        let redo = try XCTUnwrap(undo.steps.first).reverse()
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), ["Trip.jpg"])
        try redo.undo()
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), ["TRIP.jpg"])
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
