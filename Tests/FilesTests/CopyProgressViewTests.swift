import AppKit
import SwiftUI
import XCTest
@testable import VibeCmd

final class CopyProgressViewTests: XCTestCase {
    @MainActor
    func testPanelSizeStaysStableBetweenFiles() {
        let names = ["IMG_1042.HEIC", String(repeating: "Длинное имя ", count: 10) + ".MOV"]
        let destination = URL(fileURLWithPath: "/tmp/import")
        let hosting = NSHostingView(rootView: CopyProgressView(
            names: names, destination: destination, progress: .init(index: 0, fraction: 1)))
        let completed = hosting.fittingSize

        hosting.rootView = CopyProgressView(
            names: names, destination: destination, progress: .init(index: 1, fraction: nil))
        XCTAssertEqual(hosting.fittingSize, completed)
        hosting.rootView = CopyProgressView(
            names: names, destination: destination, progress: .init(index: 1, fraction: 0.42))
        XCTAssertEqual(hosting.fittingSize, completed)
    }
}
