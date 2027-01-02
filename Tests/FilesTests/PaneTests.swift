import XCTest
import AppKit
import Carbon.HIToolbox
import Files
@testable import VibeCmd

final class PaneTests: XCTestCase {
    @MainActor
    func testRevealingSearchResultClearsExistingFolderFilterAndSelectsItem() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let key = UUID().uuidString
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            try? manager.removeItem(at: directory)
        }
        let found = directory.appendingPathComponent("result.txt")
        try Data().write(to: found)
        let pane = Pane(key, grid: false)
        pane.load(directory)
        while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
        pane.search = "not a match"
        XCTAssertTrue(pane.visible.isEmpty)

        pane.load(directory, revealing: found)
        while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pane.selected.map(\.name), ["result.txt"])
        XCTAssertEqual(pane.search, "")
    }

    @MainActor
    func testPaneActivationUsesDraggedSplitAndIgnoresCommandBars() {
        let panes = CGRect(x: 0, y: 0, width: 1207, height: 600)
        func side(_ x: CGFloat, _ y: CGFloat) -> Bool? {
            PaneActivation.rightSide(at: CGPoint(x: x, y: y), in: panes, leftWidth: 730, dividerWidth: 7)
        }
        XCTAssertEqual(side(700, 300), false)
        XCTAssertEqual(side(737, 300), true)
        XCTAssertNil(side(733, 300))
        XCTAssertNil(side(1000, 620))
        XCTAssertNil(side(1000, -10))
    }

    func testEjectIsUnavailableForSystemRootAndOrdinaryDirectories() {
        XCTAssertFalse(Browser.isEjectableVolume(URL(fileURLWithPath: "/", isDirectory: true)))
        XCTAssertFalse(Browser.isEjectableVolume(FileManager.default.temporaryDirectory))
    }

    @MainActor
    func testUnmountReturnsPaneToTheMountParent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let volume = root.appendingPathComponent("USB", isDirectory: true)
        let child = volume.appendingPathComponent("Photos", isDirectory: true)
        let key = UUID().uuidString
        let pane = Pane(key, grid: false)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        pane.load(child)
        while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pane.location, child)

        try FileManager.default.removeItem(at: volume)
        pane.volumeDidUnmount(volume)
        while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pane.location, root)
        XCTAssertNil(pane.error)
        XCTAssertEqual(pane.offlineFolder, child)
        XCTAssertEqual(UserDefaults.standard.url(forKey: key)?.path, child.path)

        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        pane.volumeDidMount(volume)
        while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pane.location, child)
        XCTAssertNil(pane.offlineFolder)
    }

    @MainActor
    func testSessionFallsBackWithoutLosingTheSavedFolderOrPaneLayouts() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let missing = home.appendingPathComponent("Missing", isDirectory: true)
        let available = home.appendingPathComponent("Available", isDirectory: true)
        try FileManager.default.createDirectory(at: available, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        defaults.set(missing, forKey: "left")
        defaults.set(available, forKey: "right")
        Pane("left", grid: false, defaults: defaults, home: home).grid = true
        Pane("right", grid: true, defaults: defaults, home: home).grid = false

        let left = Pane("left", grid: false, defaults: defaults, home: home)
        let right = Pane("right", grid: true, defaults: defaults, home: home)
        XCTAssertTrue(left.grid)
        XCTAssertFalse(right.grid)
        right.restore()
        left.restore()
        left.refreshIfIdle()
        while left.loading || right.loading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(right.location, available)
        XCTAssertNil(right.error)
        XCTAssertEqual(left.location, home)
        XCTAssertEqual(left.offlineFolder, missing)
        XCTAssertEqual(defaults.url(forKey: "left")?.path, missing.path)
        XCTAssertTrue(left.back.isEmpty)
        XCTAssertNil(left.error)

        left.retryOfflineFolder()
        while left.loading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(left.error)
        XCTAssertEqual(left.location, home)
        XCTAssertEqual(defaults.url(forKey: "left")?.path, missing.path)

        left.load(home)
        while left.loading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(defaults.url(forKey: "left"), home)
        XCTAssertNil(left.offlineFolder)
    }

    @MainActor
    func testFavoritesNormalizePathsAndPersistEvenWhenUnreachable() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = URL(fileURLWithPath: "/Volumes/\(suite)/Photos", isDirectory: true)
        let alias = folder.appendingPathComponent("Other/..", isDirectory: true)
        let favorites = FavoriteFolders(defaults: defaults)
        favorites.toggle(alias)

        let restored = FavoriteFolders(defaults: defaults)
        XCTAssertEqual(restored.paths, [folder.path])
        XCTAssertTrue(restored.contains(folder))
        restored.remove(folder.path)
        XCTAssertTrue(FavoriteFolders(defaults: defaults).paths.isEmpty)
    }

    @MainActor
    func testCutRetainsUnmovedFilesAndClearsAfterSuccess() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = URL(fileURLWithPath: "/a file")
        let second = URL(fileURLWithPath: "/a folder", isDirectory: true)
        var clipboard = FileClipboard()

        try clipboard.write([first, second], cut: true, to: board)
        let cut = try XCTUnwrap(clipboard.read(from: board))
        XCTAssertEqual(cut.urls, [first, second])
        XCTAssertTrue(cut.cut)
        clipboard.discardStaleCut(on: board)
        XCTAssertEqual(clipboard.cutPaths, [first.path, second.path])

        try clipboard.finishMove(cut, remaining: [second], on: board)
        let remainder = try XCTUnwrap(clipboard.read(from: board))
        XCTAssertEqual(remainder.urls, [second])
        XCTAssertTrue(remainder.cut)
        XCTAssertEqual(clipboard.cutPaths, [second.path])

        try clipboard.finishMove(remainder, remaining: [], on: board)
        XCTAssertNil(clipboard.read(from: board))
        XCTAssertTrue(clipboard.cutPaths.isEmpty)
    }

    @MainActor
    func testCopyPublishesNativeFileURLsAndDoesNotConsumeThemAfterPaste() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let files = [
            URL(fileURLWithPath: "/a file.txt"),
            URL(fileURLWithPath: "/a folder", isDirectory: true)
        ]
        var clipboard = FileClipboard()
        try clipboard.write([files[0]], cut: true, to: board)
        try clipboard.write(files, cut: false, to: board)

        let native = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        XCTAssertEqual(native as? [URL], files)
        let copy = try XCTUnwrap(clipboard.read(from: board))
        XCTAssertEqual(copy.urls, files)
        XCTAssertFalse(copy.cut)
        XCTAssertTrue(clipboard.cutPaths.isEmpty)
        try clipboard.finishMove(copy, remaining: [], on: board)
        XCTAssertEqual(clipboard.read(from: board)?.urls, files)
    }

    @MainActor
    func testExternalClipboardWriteCancelsCutWithoutClearingTheNewContents() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = URL(fileURLWithPath: "/a file")
        var clipboard = FileClipboard()
        try clipboard.write([file], cut: true, to: board)
        let old = try XCTUnwrap(clipboard.read(from: board))

        board.clearContents()
        XCTAssertTrue(board.writeObjects([file as NSURL]))
        try clipboard.finishMove(old, remaining: [], on: board)
        clipboard.discardStaleCut(on: board)
        XCTAssertTrue(clipboard.cutPaths.isEmpty)
        let replacement = try XCTUnwrap(clipboard.read(from: board))
        XCTAssertEqual(replacement.urls, [file])
        XCTAssertFalse(replacement.cut)

        board.clearContents()
        XCTAssertTrue(board.setString(file.path, forType: .string))
        XCTAssertNil(clipboard.read(from: board))
    }

    func testThumbnailShortcutsUseTwoStepsAndStopAtSliderLimits() {
        XCTAssertEqual(FileAppearance.resizedThumbnail(76, larger: true), 92)
        XCTAssertEqual(FileAppearance.resizedThumbnail(76, larger: false), 60)
        XCTAssertEqual(FileAppearance.resizedThumbnail(164, larger: true), 172)
        XCTAssertEqual(FileAppearance.resizedThumbnail(52, larger: false), 44)
    }

    func testBackspaceTrashesWithoutConfirmationOnlyWithCommandAndWritableSelection() {
        typealias Action = FilePointer.BackspaceAction
        XCTAssertEqual(Action(modifiers: .command, hasSelection: true, readOnly: false), .trashImmediately)
        XCTAssertEqual(Action(modifiers: [], hasSelection: true, readOnly: false), .confirmTrash)
        XCTAssertEqual(Action(modifiers: [], hasSelection: false, readOnly: false), .previous)
        XCTAssertNil(Action(modifiers: .command, hasSelection: false, readOnly: false))
        XCTAssertNil(Action(modifiers: .command, hasSelection: true, readOnly: true))
        XCTAssertNil(Action(modifiers: [.command, .shift], hasSelection: true, readOnly: false))
    }

    @MainActor
    func testQuickLookVerticalArrowsPreserveTheColumn() throws {
        func key(_ code: Int, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                          timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                          charactersIgnoringModifiers: "", isARepeat: true, keyCode: UInt16(code)))
        }

        let up = try XCTUnwrap(Commander.quickLookRowDirection(try key(kVK_UpArrow)))
        let down = try XCTUnwrap(Commander.quickLookRowDirection(try key(kVK_DownArrow)))
        XCTAssertEqual(Commander.quickLookRowIndex(from: 4, direction: up, columns: 3, count: 8), 1)
        XCTAssertEqual(Commander.quickLookRowIndex(from: 4, direction: down, columns: 3, count: 8), 7)
        XCTAssertNil(Commander.quickLookRowIndex(from: 1, direction: up, columns: 3, count: 8))
        XCTAssertNil(Commander.quickLookRowIndex(from: 5, direction: down, columns: 3, count: 8))
        XCTAssertEqual(Commander.quickLookRowIndex(from: 4, direction: down, columns: 1, count: 8), 5)
        XCTAssertNil(Commander.quickLookRowDirection(try key(kVK_DownArrow, modifiers: .command)))
        XCTAssertNil(Commander.quickLookRowDirection(try key(kVK_RightArrow)))
    }

    func testMarqueeSelectsIntersectingTilesNotAnIndexRange() {
        let ids = (0..<6).map { URL(fileURLWithPath: "/tile\($0)") }
        let layout = FileFrames(frames: Dictionary(uniqueKeysWithValues: ids.enumerated().map { index, id in
            (id, CGRect(x: (index % 3) * 100, y: (index / 3) * 100, width: 90, height: 90))
        }))
        XCTAssertNil(layout.item(at: CGPoint(x: 95, y: 50)))
        XCTAssertNil(layout.item(at: CGPoint(x: 5, y: 250)))
        XCTAssertEqual(layout.item(at: CGPoint(x: 110, y: 120)), ids[4])
        XCTAssertEqual(layout.intersecting(CGRect(x: 95, y: 60, width: 20, height: 50)), [ids[1], ids[4]])
        XCTAssertEqual(layout.intersecting(CGRect(x: 80, y: 80, width: 30, height: 30)), [ids[0], ids[1], ids[3], ids[4]])
    }

    @MainActor
    func testArchiveHistoryIsReadOnlyAndDoesNotReplaceStartupDirectory() async throws {
        let key = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(key, isDirectory: true)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        try Data([1]).write(to: folder.appendingPathComponent("file"))
        let zip = root.appendingPathComponent("test.zip")
        try ArchiveJob(sources: [folder], target: zip, format: .zip, level: .normal, password: nil).run()
        let pane = Pane(key, grid: true)
        func waitForLoad() async throws {
            while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertNil(pane.error)
        }
        pane.load(root)
        try await waitForLoad()
        let file = try XCTUnwrap(pane.visible.first { $0.name == "test.zip" })
        pane.selectContext(file.id)
        XCTAssertEqual(pane.selectedArchive, file.id)
        let directory = try XCTUnwrap(pane.visible.first(where: \.folder))
        pane.select(directory.id, toggling: true)
        XCTAssertNil(pane.selectedArchive)
        pane.load(zip, archive: zip)
        try await waitForLoad()
        XCTAssertTrue(pane.readOnly)
        let nested = try XCTUnwrap(pane.visible.first)
        pane.load(nested.id)
        try await waitForLoad()
        XCTAssertEqual(pane.visible.map(\.name), ["file"])
        XCTAssertEqual(UserDefaults.standard.url(forKey: key)?.path, root.path)
        pane.load(root)
        try await waitForLoad()
        XCTAssertFalse(pane.readOnly)
        pane.navigate(.previous)
        try await waitForLoad()
        XCTAssertTrue(pane.readOnly)
        XCTAssertEqual(pane.visible.map(\.name), ["file"])
        pane.navigate(.next)
        try await waitForLoad()
        XCTAssertFalse(pane.readOnly)
    }

    @MainActor
    func testReturningToParentSelectsTheFolderJustLeft() async throws {
        let key = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(key, isDirectory: true)
        let child = root.appendingPathComponent("child", isDirectory: true)
        let sibling = root.appendingPathComponent("sibling", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)

        let pane = Pane(key, grid: true)
        func waitForLoad() async throws {
            while pane.loading { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertNil(pane.error)
        }
        pane.load(root)
        try await waitForLoad()
        pane.load(child)
        try await waitForLoad()
        pane.navigate(.previous)
        try await waitForLoad()
        XCTAssertEqual(pane.selected.map(\.name), ["child"])

        pane.load(sibling)
        try await waitForLoad()
        pane.load(root)
        try await waitForLoad()
        XCTAssertEqual(pane.selected.map(\.name), ["sibling"])

        pane.load(child)
        try await waitForLoad()
        pane.load(sibling)
        try await waitForLoad()
        XCTAssertTrue(pane.selection.isEmpty)
    }

    @MainActor
    func testFailedNavigationPreservesLocationSelectionAndForwardHistory() async throws {
        try await withTemporaryPane { pane, root in
            let child = root.appendingPathComponent("child", isDirectory: true)
            let sibling = root.appendingPathComponent("sibling", isDirectory: true)
            for folder in [child, sibling] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            pane.load(root)
            try await waitForLoad(pane)
            pane.load(child)
            try await waitForLoad(pane)
            pane.navigate(.previous)
            try await waitForLoad(pane)

            let missing = root.appendingPathComponent("missing", isDirectory: true)
            pane.load(missing)
            try await waitForLoad(pane)
            XCTAssertNotNil(pane.error)
            XCTAssertEqual(pane.location, root)
            XCTAssertEqual(pane.selected.map(\.name), ["child"])
            XCTAssertEqual(pane.visible.map(\.name), ["child", "sibling"])

            pane.navigate(.next)
            try await waitForLoad(pane)
            XCTAssertNil(pane.error)
            XCTAssertEqual(pane.location, child)
            pane.navigate(.previous)
            try await waitForLoad(pane)
            pane.load(sibling)
            try await waitForLoad(pane)
            XCTAssertEqual(pane.location, sibling)
            XCTAssertTrue(pane.forward.isEmpty)
        }
    }

    @MainActor
    func testGridSortsByFormatInBothDirectionsWithFoldersFirst() async throws {
        try await withTemporaryPane { pane, root in
            pane.grid = true
            try FileManager.default.createDirectory(at: root.appendingPathComponent("z.folder"), withIntermediateDirectories: false)
            for name in ["a.png", "b.jpg", "c.JPEG", "README"] {
                try Data().write(to: root.appendingPathComponent(name))
            }
            pane.load(root)
            try await waitForLoad(pane)
            XCTAssertNil(pane.error)

            pane.sort(by: .format)
            XCTAssertEqual(pane.visible.map(\.name), ["z.folder", "b.jpg", "c.JPEG", "a.png", "README"])
            pane.sort(by: .format)
            XCTAssertEqual(pane.visible.map(\.name), ["z.folder", "a.png", "c.JPEG", "b.jpg", "README"])
        }
    }

    @MainActor
    func testRefreshAppliesHiddenFilesAndSortingAndDropsRemovedSelection() async throws {
        try await withTemporaryPane { pane, root in
            let folder = root.appendingPathComponent("folder", isDirectory: true)
            let small = root.appendingPathComponent("a.txt")
            let large = root.appendingPathComponent("z.txt")
            let hidden = root.appendingPathComponent(".hidden")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data([1]).write(to: small)
            try Data([1, 2, 3]).write(to: large)
            try Data([1, 2]).write(to: hidden)

            pane.load(root)
            try await waitForLoad(pane)
            XCTAssertNil(pane.error)
            XCTAssertEqual(pane.visible.map(\.name), ["folder", "a.txt", "z.txt"])
            pane.sort(by: .size)
            XCTAssertEqual(pane.visible.map(\.name), ["folder", "z.txt", "a.txt"])
            pane.sort(by: .size)
            XCTAssertEqual(pane.visible.map(\.name), ["folder", "a.txt", "z.txt"])

            pane.selectAllVisible()
            try FileManager.default.removeItem(at: small)
            pane.hidden = true
            pane.load()
            try await waitForLoad(pane)
            XCTAssertNil(pane.error)
            XCTAssertEqual(pane.visible.map(\.name), ["folder", ".hidden", "z.txt"])
            XCTAssertEqual(pane.selected.map(\.name), ["folder", "z.txt"])
        }
    }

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
        pane.replaceSelection([])
        XCTAssertTrue(pane.selection.isEmpty)
        XCTAssertEqual(pane.moveCursor(by: 1, extending: true), ids[0])
        XCTAssertEqual(pane.selection, [ids[0]])
        pane.selectAllVisible()
        XCTAssertEqual(pane.selection, Set(ids))
        pane.search = "c"
        pane.replaceSelection([])
        pane.selectAllVisible()
        XCTAssertEqual(pane.selection, [ids[2]])
    }

    @MainActor
    private func withTemporaryPane(_ test: (Pane, URL) async throws -> Void) async throws {
        let key = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(key, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        try await test(Pane(key, grid: false), root)
    }

    @MainActor
    private func waitForLoad(_ pane: Pane) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while pane.loading, clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        _ = try XCTUnwrap(pane.loading ? nil : pane.location, "Pane did not finish loading")
    }
}
