import XCTest
import Files
import ImageIO
import UniformTypeIdentifiers

final class FilesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testDirectoryLinkNavigatesToItsTargetWithoutReclassifyingTheEntry() throws {
        let fm = FileManager.default
        let volumeLink = root.appendingPathComponent("Macintosh HD")
        let volume = URL(fileURLWithPath: "/", isDirectory: true)
        let file = root.appendingPathComponent("file.txt")
        let fileLink = root.appendingPathComponent("file-link")
        let app = root.appendingPathComponent("Test.app", isDirectory: true)
        let appLink = root.appendingPathComponent("app-link")
        try Data().write(to: file)
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: volumeLink, withDestinationURL: volume)
        try fm.createSymbolicLink(at: fileLink, withDestinationURL: file)
        try fm.createSymbolicLink(at: appLink, withDestinationURL: app)

        let entries = try Entry.read(root, hidden: false)
        let link = try XCTUnwrap(entries.first { $0.name == volumeLink.lastPathComponent })
        XCTAssertFalse(link.folder)
        XCTAssertEqual(link.id.lastPathComponent, volumeLink.lastPathComponent)
        XCTAssertEqual(try link.directoryForNavigation(), volume)
        for url in [fileLink, appLink] {
            let entry = try XCTUnwrap(entries.first { $0.name == url.lastPathComponent })
            XCTAssertNil(try entry.directoryForNavigation())
        }
    }

    func testCopyConflictReplacesOnlyAfterConfirmation() async throws {
        let destination = root.appendingPathComponent("copies")
        let file = root.appendingPathComponent("photo.jpg")
        let target = destination.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data([1]).write(to: file)
        try Data([2]).write(to: target)

        try await CopyConflict.copy([file], to: destination, control: CopyControl(), resolve: { existing, canReplace in
            XCTAssertEqual(existing, target)
            XCTAssertTrue(canReplace)
            XCTAssertEqual(try? Data(contentsOf: existing), Data([2]))
            return .replace
        }, progress: { _ in })

        XCTAssertEqual(try Data(contentsOf: target), Data([1]))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["photo.jpg"])
    }

    @MainActor
    func testPausedPublishDoesNotBlockMainActorAndCanBeCancelled() async throws {
        let staged = root.appendingPathComponent("photo.jpg")
        let destination = root.appendingPathComponent("copies")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data([1]).write(to: staged)
        let control = CopyControl()
        control.setPaused(true)
        var conflict = CopyConflict(resolve: { _, _ in .skip })
        let cancel = Task { @MainActor in control.cancel() }
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(2))
            control.setPaused(false)
        }
        defer { watchdog.cancel() }
        do {
            _ = try await conflict.publish(staged, to: destination, control: control)
            XCTFail("Publishing should stop while paused")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: staged), Data([1]))
        }
        await cancel.value
    }

    func testKeepBothSkipsTakenNamesAndDoesNotOfferReplacingTheSource() async throws {
        let file = root.appendingPathComponent("photo.jpg")
        let second = root.appendingPathComponent("photo 2.jpg")
        try Data([1]).write(to: file)
        try Data([2]).write(to: second)

        try await CopyConflict.copy([file], to: root, control: CopyControl(), resolve: { _, canReplace in
            XCTAssertFalse(canReplace)
            return .keepBoth
        }, progress: { _ in })

        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertEqual(try Data(contentsOf: second), Data([2]))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("photo 3.jpg")), Data([1]))
    }

    func testKeepBothAsksAgainAndKeepBothAllOnlyAffectsConflicts() async throws {
        let destination = root.appendingPathComponent("copies")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let conflicts = ["first", "second", "third"]
        let sources = try (conflicts + ["unique"]).map { name in
            let source = root.appendingPathComponent("\(name).txt")
            try Data([1]).write(to: source)
            return source
        }
        for name in conflicts { try Data([2]).write(to: destination.appendingPathComponent("\(name).txt")) }
        try Data([3]).write(to: destination.appendingPathComponent("third 2.txt"))

        let secondPrompt = expectation(description: "Keeping both once still prompts for the next conflict")
        try await CopyConflict.copy(sources, to: destination, control: CopyControl(), resolve: { target, _ in
            switch target.lastPathComponent {
            case "first.txt": return .keepBoth
            case "second.txt":
                secondPrompt.fulfill()
                return .keepBothAll
            default:
                XCTFail("Unexpected prompt for \(target.lastPathComponent)")
                return .skip
            }
        }, progress: { _ in })
        await fulfillment(of: [secondPrompt], timeout: 1)

        for name in conflicts {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("\(name).txt")), Data([2]))
        }
        for name in ["first 2.txt", "second 2.txt", "third 3.txt", "unique.txt"] {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), Data([1]))
        }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("third 2.txt")), Data([3]))
    }

    func testReplaceAllStillPromptsForAnObjectThatCannotBeReplaced() async throws {
        let fm = FileManager.default
        let destination = root.appendingPathComponent("copies")
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let sources = try ["first", "all", "same-file", "next", "unique"].map { name in
            let source = root.appendingPathComponent(name)
            try Data([1]).write(to: source)
            let target = destination.appendingPathComponent(name)
            if name == "same-file" { try fm.linkItem(at: source, to: target) }
            else if name != "unique" { try Data([2]).write(to: target) }
            return source
        }

        let allPrompt = expectation(description: "Single replacement does not apply to the next conflict")
        let protectedPrompt = expectation(description: "Replacement policy does not bypass the source check")
        try await CopyConflict.copy(sources, to: destination, control: CopyControl(), resolve: { target, canReplace in
            switch target.lastPathComponent {
            case "first":
                XCTAssertTrue(canReplace)
                return .replace
            case "all":
                XCTAssertTrue(canReplace)
                allPrompt.fulfill()
                return .replaceAll
            case "same-file":
                XCTAssertFalse(canReplace)
                protectedPrompt.fulfill()
                return .keepBoth
            default:
                XCTFail("Unexpected prompt for \(target.lastPathComponent)")
                return .skip
            }
        }, progress: { _ in })
        await fulfillment(of: [allPrompt, protectedPrompt], timeout: 1, enforceOrder: true)

        for name in ["first", "all", "same-file", "same-file 2", "next", "unique"] {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), Data([1]))
        }
        XCTAssertEqual(try Data(contentsOf: sources[2]), Data([1]))
    }

    func testUndoReplacementRestoresOldFileAndPreservesSource() async throws {
        let destination = root.appendingPathComponent("copies")
        let file = root.appendingPathComponent(UUID().uuidString)
        let target = destination.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data([1]).write(to: file)
        try Data([2]).write(to: target)
        let log = FileUndoLog()

        try await CopyConflict.copy([file], to: destination, control: CopyControl(), resolve: { _, _ in .replace },
                                    undo: log, progress: { _ in })
        XCTAssertEqual(try Data(contentsOf: target), Data([1]))
        let redo = try XCTUnwrap(log.steps.last).reverse()
        XCTAssertEqual(try Data(contentsOf: target), Data([2]))
        let undoAgain = try redo.reverse()
        XCTAssertEqual(try Data(contentsOf: target), Data([1]))
        try undoAgain.undo()
        XCTAssertEqual(try Data(contentsOf: target), Data([2]))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        try removeTrashedTestCopy(named: target.lastPathComponent)
    }

    func testUndoCopyUsesKeepBothNameAndRejectsModifiedNestedFile() async throws {
        let folder = root.appendingPathComponent(UUID().uuidString)
        let child = folder.appendingPathComponent("nested")
        let copy = root.appendingPathComponent("\(folder.lastPathComponent) 2")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: child)
        let log = FileUndoLog()
        func copyFolder() async throws -> FileUndoStep {
            try await CopyConflict.copy([folder], to: root, control: CopyControl(), resolve: { _, _ in .keepBoth },
                                        undo: log, progress: { _ in })
            return try XCTUnwrap(log.steps.last)
        }
        let firstCopy = try await copyFolder()
        let redo = try firstCopy.reverse()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        _ = try redo.reverse()
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent("nested")), Data([1]))
        try FileManager.default.removeItem(at: copy)

        let step = try await copyFolder()
        let copiedChild = copy.appendingPathComponent(child.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: copiedChild), Data([1]))
        try Data([2, 3]).write(to: copiedChild)
        XCTAssertThrowsError(try step.undo())
        XCTAssertEqual(try Data(contentsOf: copiedChild), Data([2, 3]))
        XCTAssertEqual(try Data(contentsOf: child), Data([1]))
    }

    func testUndoPartialMoveDoesNotOverwriteOccupiedOriginal() throws {
        let destination = root.appendingPathComponent("moved")
        let file = root.appendingPathComponent("first")
        let existing = root.appendingPathComponent("second")
        let moved = destination.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data([1]).write(to: file)
        try Data([2]).write(to: existing)
        try Data([3]).write(to: destination.appendingPathComponent(existing.lastPathComponent))
        let log = FileUndoLog()

        XCTAssertThrowsError(try FileAction.move(destination).run([file, existing], undo: log))
        XCTAssertEqual(log.steps.count, 1)
        let step = try XCTUnwrap(log.steps.first)
        try Data([4]).write(to: file)
        XCTAssertThrowsError(try step.undo())
        XCTAssertEqual(try Data(contentsOf: moved), Data([1]))
        XCTAssertEqual(try Data(contentsOf: file), Data([4]))
        try FileManager.default.removeItem(at: file)
        let redo = try step.reverse()
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
        try Data([5]).write(to: moved)
        XCTAssertThrowsError(try redo.reverse())
        XCTAssertEqual(try Data(contentsOf: moved), Data([5]))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        try FileManager.default.removeItem(at: moved)
        _ = try redo.reverse()
        XCTAssertEqual(try Data(contentsOf: moved), Data([1]))
    }

    func testUndoTrashRestoresOriginal() throws {
        let file = root.appendingPathComponent(UUID().uuidString)
        let log = FileUndoLog()
        try Data([1]).write(to: file)
        try FileAction.trash.run([file], undo: log)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let redo = try XCTUnwrap(log.steps.last).reverse()
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        let undoAgain = try redo.reverse()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try undoAgain.undo()
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }

    private func removeTrashedTestCopy(named name: String) throws {
        let manager = FileManager.default
        let trash = try manager.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: root, create: false)
        let item = trash.appendingPathComponent(name)
        if manager.fileExists(atPath: item.path) { try manager.removeItem(at: item) }
    }

    func testSkipAsksAgainAndSkipAllOnlyAffectsConflictingFiles() async throws {
        let destination = root.appendingPathComponent("copies")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let conflicts = ["skip", "skip-all", "no-prompt"]
        let sources = try (["first"] + conflicts + ["last"]).map { name in
            let url = root.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return url
        }
        for name in conflicts { try Data([2]).write(to: destination.appendingPathComponent(name)) }
        let secondPrompt = expectation(description: "The next conflict still prompts after a single skip")
        try await CopyConflict.copy(sources, to: destination, control: CopyControl(), resolve: { target, _ in
            switch target.lastPathComponent {
            case "skip": return .skip
            case "skip-all":
                secondPrompt.fulfill()
                return .skipAll
            default:
                XCTFail("Unexpected prompt for \(target.lastPathComponent)")
                return .skip
            }
        }, progress: { _ in })
        await fulfillment(of: [secondPrompt], timeout: 1)
        for name in conflicts {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), Data([2]))
        }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("last")), Data([1]))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)),
                       Set(["first", "last"] + conflicts))
    }

    func testCopyProgressTracksFilesAndDoesNotOverwrite() throws {
        let fm = FileManager.default
        let file = root.appendingPathComponent("file")
        let folder = root.appendingPathComponent("folder")
        let destination = root.appendingPathComponent("copies")
        try Data([1, 2, 3]).write(to: file)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: file)

        let operation = FileAction.copy(destination)
        var updates: [FileCopyProgress] = []
        try operation.run([file, folder]) { updates.append($0) }
        XCTAssertEqual(updates.first?.fraction, 0)
        XCTAssertEqual(updates.filter { $0.fraction == 1 }.map(\.index), [0, 1])
        XCTAssertNil(updates.first { $0.index == 1 }?.fraction)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("folder/link").path), file.path)

        try Data([4]).write(to: file)
        updates.removeAll()
        XCTAssertThrowsError(try operation.run([file]) { updates.append($0) })
        XCTAssertFalse(updates.contains { $0.fraction == 1 })
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("file")), Data([1, 2, 3]))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: destination.path)), ["file", "folder"])
    }

    func testCancelStopsCopyAndKeepsCompletedFiles() throws {
        let destination = root.appendingPathComponent("copies")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let sources = try ["first", "second", "third"].map { name in
            let file = root.appendingPathComponent(name)
            try Data([1, 2, 3]).write(to: file)
            return file
        }
        let control = CopyControl()
        XCTAssertThrowsError(try FileAction.copy(destination).run(sources, copyControl: control) { update in
            if update.index == 1 { control.cancel() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["first"])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("first")), Data([1, 2, 3]))
    }

    func testFolderReportsOverallAndNestedFileProgressAndCanBeCancelledBeforePublishing() async throws {
        let fm = FileManager.default
        let source = root.appendingPathComponent("videos", isDirectory: true)
        let nested = source.appendingPathComponent("season", isDirectory: true)
        let destination = root.appendingPathComponent("copies", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let data = Data(repeating: 7, count: 1024 * 1024)
        try data.write(to: source.appendingPathComponent("first.mov"))
        try data.write(to: nested.appendingPathComponent("second.mov"))
        let copy = FileAction.copy(destination)

        let control = CopyControl()
        var cancelledDuringCopy = false
        XCTAssertThrowsError(try copy.run([source], copyControl: control) { update in
            if let fraction = update.fraction, fraction > 0, fraction < 1 {
                cancelledDuringCopy = true
                control.cancel()
            }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(cancelledDuringCopy)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), [])

        var updates: [FileCopyProgress] = []
        try await CopyConflict.copy([source], to: destination, control: CopyControl(), resolve: { _, _ in
            XCTFail("Unexpected conflict")
            return .skip
        }) { update in
            updates.append(update)
        }
        let fractions = updates.compactMap(\.fraction)
        XCTAssertFalse(updates.isEmpty)
        XCTAssertTrue(updates.allSatisfy(\.isFolder))
        XCTAssertEqual(fractions.first, 0)
        XCTAssertEqual(fractions.last, 1)
        XCTAssertEqual(fractions, fractions.sorted())
        let completedFiles = updates.filter { $0.item?.fraction == 1 }
        XCTAssertEqual(Set(completedFiles.compactMap { $0.item?.path }), ["first.mov", "season/second.mov"])
        XCTAssertEqual(completedFiles.compactMap(\.fraction), [0.5, 0.99])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("videos/season/second.mov")), data)
    }

    func testPauseAndResumeBetweenFiles() async throws {
        let destination = root.appendingPathComponent("copies")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let sources = try ["first", "second"].map { name in
            let file = root.appendingPathComponent(name)
            try Data([1]).write(to: file)
            return file
        }
        let control = CopyControl()
        let paused = expectation(description: "First copy completed and the batch was paused")
        let startedWhilePaused = expectation(description: "Second file started while paused")
        startedWhilePaused.isInverted = true
        let worker = Task.detached {
            try FileAction.copy(destination).run(sources, copyControl: control) { update in
                if update.index == 0, update.fraction == 1 {
                    control.setPaused(true)
                    paused.fulfill()
                } else if update.index == 1, update.fraction == 0, control.isPaused {
                    startedWhilePaused.fulfill()
                }
            }
        }
        await fulfillment(of: [paused], timeout: 1)
        await fulfillment(of: [startedWhilePaused], timeout: 0.05)
        control.setPaused(false)
        try await worker.value
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)), ["first", "second"])
    }

    func testFolderChildCountIncludesHiddenEntriesWithoutTraversingSubfolders() async throws {
        let emptyCount = try await Entry.childCount(in: root)
        XCTAssertEqual(emptyCount, 0)

        let nested = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data().write(to: nested.appendingPathComponent("nested-file"))
        try Data().write(to: root.appendingPathComponent(".hidden"))
        try Data().write(to: root.appendingPathComponent("file"))

        let count = try await Entry.childCount(in: root)
        XCTAssertEqual(count, 3)
    }

    func testFolderSizeIncludesHiddenAndNestedFilesButDoesNotFollowLinks() async throws {
        let nested = root.appendingPathComponent(".nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let empty = try await FolderSize.calculate(at: root)
        XCTAssertEqual(empty.bytes, 0)
        XCTAssertFalse(empty.incomplete)

        let file = root.appendingPathComponent("file")
        try Data([1, 2, 3]).write(to: file)
        try Data([4, 5]).write(to: nested.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(at: nested.appendingPathComponent("link"), withDestinationURL: file)
        let size = try await FolderSize.calculate(at: root)
        XCTAssertEqual(size.bytes, 5)
        XCTAssertFalse(size.incomplete)
    }

    func testArchiveRoundTrip() throws {
        let folder = root.appendingPathComponent("Папка")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let content = Data(repeating: 42, count: 150_000)
        try content.write(to: folder.appendingPathComponent(".hidden"))
        let second = root.appendingPathComponent("two words")
        try Data([1, 2]).write(to: second)
        for format in [ArchiveFormat.zip, .sevenZip, .tar] {
            let target = root.appendingPathComponent("test.\(format.rawValue)")
            let job = ArchiveJob(sources: [folder, second], target: target, format: format, level: .normal, password: nil)
            try job.run()
            XCTAssertThrowsError(try job.run())
            let archive = try ArchiveIndex(target)
            let top = try archive.entries(at: target, hidden: false)
            XCTAssertEqual(Set(top.map(\.name)), ["Папка", "two words"])
            let nested = try XCTUnwrap(top.first(where: \.folder))
            XCTAssertTrue(try archive.entries(at: nested.id, hidden: false).isEmpty)
            let children = try archive.entries(at: nested.id, hidden: true)
            XCTAssertEqual(children.map(\.name), [".hidden"])
            XCTAssertEqual(children.first?.size, content.count)
            XCTAssertFalse(FileManager.default.fileExists(atPath: nested.id.path))
            let destination = root.appendingPathComponent("unpacked-\(format.rawValue)", isDirectory: true)
            try ArchiveExtraction.extract(target, to: destination)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("Папка/.hidden")), content)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("two words")), Data([1, 2]))
            XCTAssertThrowsError(try ArchiveExtraction.extract(target, to: destination))
            let extracted = root.appendingPathComponent("out-\(format.rawValue)")
            try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: false)
            XCTAssertEqual(try extract(target, to: extracted), 0)
            XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("Папка/.hidden")), content)
            XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("two words")), Data([1, 2]))
        }
    }

    func testArchiveWithLinkLeavesNoPartialFolder() throws {
        let source = root.appendingPathComponent("file")
        let link = root.appendingPathComponent("link")
        let tar = root.appendingPathComponent("test.tar")
        let target = root.appendingPathComponent("unpacked", isDirectory: true)
        try Data([1]).write(to: source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        try ArchiveJob(sources: [source, link], target: tar, format: .tar, level: .store, password: nil).run()
        XCTAssertThrowsError(try ArchiveExtraction.extract(tar, to: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 3)
    }

    func testPasswordZIPAndRecursiveDestination() throws {
        let source = root.appendingPathComponent("photo.jpg")
        let content = Data([4, 2, 1])
        try content.write(to: source)
        let zip = root.appendingPathComponent("protected.zip")
        XCTAssertThrowsError(try ArchiveJob(sources: [root], target: zip, format: .zip, level: .fast, password: nil).run())
        try ArchiveJob(sources: [source], target: zip, format: .zip, level: .store, password: "test-only").run()
        XCTAssertEqual(try ArchiveIndex(zip).entries(at: zip, hidden: false).map(\.name), ["photo.jpg"])
        let output = root.appendingPathComponent("photos", isDirectory: true)
        XCTAssertThrowsError(try ArchiveExtraction.extract(zip, to: output, password: "incorrect"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        try ArchiveExtraction.extract(zip, to: output, password: "test-only")
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("photo.jpg")), content)
        for password in ["incorrect", "test-only"] {
            let destination = root.appendingPathComponent(password)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let status = try extract(zip, to: destination, password: password)
            if password == "incorrect" { XCTAssertNotEqual(status, 0) }
            else {
                XCTAssertEqual(status, 0)
                XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("photo.jpg")), content)
            }

        }
    }

    func testCompressionLevels() throws {
        let source = root.appendingPathComponent("repeated.txt")
        let content = Data(repeating: 65, count: 64_000)
        try content.write(to: source)
        for format in [ArchiveFormat.zip, .sevenZip] {
            for level in Compression.allCases {
                let target = root.appendingPathComponent("level-\(level.rawValue).\(format.rawValue)")
                try ArchiveJob(sources: [source], target: target, format: format, level: level, password: nil).run()
                let bytes = try XCTUnwrap(target.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                if level == .store { XCTAssertGreaterThanOrEqual(bytes, content.count) }
                else { XCTAssertLessThan(bytes, content.count) }
            }
        }
    }

    private func extract(_ archive: URL, to directory: URL, password: String? = nil) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = (password.map { ["--passphrase", $0] } ?? []) + ["-xf", archive.path, "-C", directory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testPortraitPhotoMetadata() async throws {
        let url = root.appendingPathComponent("portrait.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "Canon EOS R5"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [100]]
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let result = try await MediaInfo.read(url)
        let info = try XCTUnwrap(result)
        XCTAssertEqual(info.resolution, "16 × 32")
        XCTAssertEqual(info.camera, "Canon EOS R5")
        XCTAssertEqual(info.exposure, "ISO 100")
        XCTAssertNil(info.lens)
    }

    func testTransferAndConflict() throws {
        let source = root.appendingPathComponent("a")
        let destination = root.appendingPathComponent("out")
        let target = destination.appendingPathComponent("a")
        try FileAction.create(root, "out").run([])
        try Data([1]).write(to: source)
        try FileAction.copy(destination).run([source])
        try Data([2]).write(to: source)
        XCTAssertThrowsError(try FileAction.move(destination).run([source]))
        XCTAssertThrowsError(try FileAction.copy(destination).run([source]))
        XCTAssertEqual(try Data(contentsOf: target), Data([1]))
        try FileAction.rename("b").run([target])
        try FileAction.move(destination).run([source])
        XCTAssertEqual(try Data(contentsOf: target), Data([2]))
        XCTAssertEqual(try Entry.read(root, hidden: false).map(\.name), ["out"])
    }

    func testFileListFormatsUseExtensionsWithoutTreatingFoldersAsFiles() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("example.jpg"), withIntermediateDirectories: false)
        for name in ["photo.jPeG", "notes.TXT", "README", "archive.tar.gz", ".gitignore"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        let entries = try Entry.read(root, hidden: true)
        let formats = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            entry.format.map { (entry.name, $0) }
        })
        XCTAssertEqual(formats, ["photo.jPeG": "JPEG", "notes.TXT": "TXT", "archive.tar.gz": "GZ"])
        let displayNames = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.nameWithoutExtension) })
        XCTAssertEqual(displayNames, [
            "example.jpg": "example.jpg", "photo.jPeG": "photo", "notes.TXT": "notes",
            "README": "README", "archive.tar.gz": "archive.tar", ".gitignore": ".gitignore"
        ])
    }

    func testCreateTextDocumentAddsExtensionAndDoesNotOverwrite() throws {
        try FileAction.createText(root, "notes").run([])
        let document = root.appendingPathComponent("notes.txt")
        XCTAssertEqual(try Data(contentsOf: document), Data())
        try FileAction.createText(root, "other.TXT").run([])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("other.TXT")), Data())

        let existing = Data("keep me".utf8)
        try existing.write(to: document)
        XCTAssertThrowsError(try FileAction.createText(root, "notes").run([]))
        XCTAssertEqual(try Data(contentsOf: document), existing)
        XCTAssertThrowsError(try FileAction.createText(root, "../outside").run([]))
    }

    func testRejectTraversalAndRecursiveCopy() throws {
        for name in ["", ".", "..", "../outside", "x/y"] {
            XCTAssertThrowsError(try FileAction.create(root, name).run([]))
        }
        try FileAction.create(root, ".hidden").run([])
        XCTAssertTrue(try Entry.read(root, hidden: false).isEmpty)
        let nested = try XCTUnwrap(Entry.read(root, hidden: true).first)
        XCTAssertThrowsError(try FileAction.copy(nested.id).run([root]))
    }
}
