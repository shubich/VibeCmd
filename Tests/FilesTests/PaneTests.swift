import XCTest
@testable import VibeCmd

final class PaneTests: XCTestCase {
    @MainActor
    func testSelectionAndContextTarget() async throws {
        let key = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(key, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        for name in ["a", "b", "c", "d"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        let pane = Pane(key, grid: false)
        pane.load(root)
        while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
        let ids = pane.visible.map(\.id)
        guard ids.count == 4 else { return XCTFail(pane.error ?? "Expected four entries") }
        pane.select(ids[0])
        pane.select(ids[2], toggling: true)
        pane.selectContext(ids[0])
        XCTAssertEqual(pane.selection, [ids[0], ids[2]])
        pane.selectContext(ids[1])
        XCTAssertEqual(pane.selection, [ids[1]])
        pane.select(ids[3], extending: true)
        XCTAssertEqual(pane.selection, Set(ids[1...3]))
        XCTAssertEqual(pane.moveCursor(by: -1, extending: true), ids[2])
        XCTAssertEqual(pane.selection, Set(ids[1...2]))
        XCTAssertEqual(pane.moveCursor(by: -2, extending: true), ids[0])
        XCTAssertEqual(pane.selection, Set(ids[0...1]))
    }
}
