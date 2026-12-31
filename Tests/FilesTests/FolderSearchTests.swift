import Foundation
import XCTest
import Files

final class FolderSearchTests: XCTestCase {
    func testCombinesFiltersAcrossSubfoldersAndRespectsHiddenAndSymlinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let scope = root.appendingPathComponent("photos", isDirectory: true)
        let nested = scope.appendingPathComponent("one/two", isDirectory: true)
        let hidden = scope.appendingPathComponent(".hidden", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        for path in [nested, hidden, outside] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
        let reference = Date(timeIntervalSince1970: 1_730_000_000)
        func file(_ name: String, in folder: URL, count: Int = 12, date: Date? = nil) throws -> URL {
            let target = folder.appendingPathComponent(name)
            try Data(repeating: 1, count: count).write(to: target)
            try fm.setAttributes([.modificationDate: date ?? reference], ofItemAtPath: target.path)
            return target
        }
        let found = try file("Holiday.JPEG", in: nested)
        let hiddenMatch = try file("holiday-hidden.jpg", in: hidden)
        _ = try file("holiday.jpg", in: outside)
        _ = try file("holiday-small.jpg", in: nested, count: 2)
        _ = try file("holiday-old.jpg", in: nested, date: reference.addingTimeInterval(-200))
        _ = try file("holiday.png", in: nested)
        _ = try file("other.jpg", in: nested)
        try fm.createSymbolicLink(at: scope.appendingPathComponent("link"), withDestinationURL: outside)

        func search(hidden: Bool) throws -> FolderSearch.Result {
            try FolderSearch(root: scope, hidden: hidden, name: "HOLIDAY", format: ".jpg",
                             minBytes: 10, maxBytes: 12, modifiedFrom: reference,
                             modifiedBefore: reference.addingTimeInterval(1)).run()
        }
        func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().path }
        XCTAssertEqual(try search(hidden: false).matches.map { canonical($0.id) }, [canonical(found)])
        XCTAssertEqual(Set(try search(hidden: true).matches.map { canonical($0.id) }), [canonical(found), canonical(hiddenMatch)])
    }

    func testMissingRootIsReportedInsteadOfShowingNoMatches() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try FolderSearch(root: root, hidden: false, name: "photo", format: "").run())
    }
}
