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
