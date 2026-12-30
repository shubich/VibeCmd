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
