import XCTest
import Files
@testable import VibeCmd

final class DeviceMediaGroupingTests: XCTestCase {
    func testFormatsGroupMixedCaseAndJPEGAliasesWithoutLosingUnknownFiles() {
        let names = ["clip.Mp4", "photo.JPG", "untitled", "portrait.jpeg", "cover.png"]
        let layout = DeviceMediaGrouping(formats: names.map { ($0, FileFormat.fromFilename($0)) })

        XCTAssertEqual(layout.children(at: []), [.format("JPEG"), .format("MP4"), .format("PNG"), .unknownFormat])
        XCTAssertEqual(layout.files(at: [.format("JPEG")]), ["photo.JPG", "portrait.jpeg"])
        XCTAssertEqual(layout.files(at: [.unknownFormat]), ["untitled"])
    }

    func testOnlyExplicitAndroidIdentityEnablesGrouping() {
        XCTAssertTrue(AndroidMediaDevice.matches(vendor: 0x04e8, names: ["SM-A266B", "Camera", "SAMSUNG_Android"]))
        XCTAssertTrue(AndroidMediaDevice.matches(vendor: 0x18d1, names: ["Android Phone"]))
        XCTAssertFalse(AndroidMediaDevice.matches(vendor: 0x05ac, names: ["iPhone", "Android"]))
        XCTAssertFalse(AndroidMediaDevice.matches(vendor: 0x04e8, names: ["Samsung Camera", "MTP"]))
    }

    func testFoldersKeepNestedPathsSeparateAndDoNotHideUnfiledMedia() {
        let layout = DeviceMediaGrouping([
            ("camera", ["Internal storage", "DCIM", "Camera"], nil),
            ("sd-camera", ["SD card", "DCIM", "Camera"], nil),
            ("download", ["Internal storage", "Download"], nil),
            ("root", [], nil)
        ])
        let storage: DeviceMediaGrouping<String>.Group = .folder("Internal storage")
        XCTAssertTrue(layout.usesFolders)
        XCTAssertEqual(layout.children(at: []), [storage, .folder("SD card")])
        XCTAssertEqual(layout.children(at: [storage]), [.folder("DCIM"), .folder("Download")])
        XCTAssertEqual(layout.files(at: [storage, .folder("DCIM"), .folder("Camera")]), ["camera"])
        XCTAssertEqual(layout.files(at: [.folder("SD card"), .folder("DCIM"), .folder("Camera")]), ["sd-camera"])
        XCTAssertEqual(layout.files(at: []), ["root"])
        XCTAssertEqual(layout.existingPath([storage, .folder("Removed")]), [storage])
    }

    func testMissingFoldersGroupByMonthAndKeepUndatedMediaLast() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3_600))
        func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day)))
        }
        let layout = DeviceMediaGrouping([
            ("unknown", [], nil),
            ("old", [], try date(2025, 1, 28)),
            ("new", [], try date(2026, 1, 20)),
            ("first", [], try date(2026, 1, 1))
        ], calendar: calendar)
        let january: DeviceMediaGrouping<String>.Group = .month(try date(2026, 1, 1))
        XCTAssertFalse(layout.usesFolders)
        XCTAssertEqual(layout.children(at: []), [january, .month(try date(2025, 1, 1)), .undated])
        XCTAssertEqual(layout.files(at: [january]), ["new", "first"])
        XCTAssertEqual(layout.files(at: [.undated]), ["unknown"])
    }
}
