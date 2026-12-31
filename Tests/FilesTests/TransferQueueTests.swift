import Foundation
import XCTest
import Files
@testable import VibeCmd

final class TransferQueueTests: XCTestCase {
    func testQueueRunsOneJobAtATimeAndRetriesAtEnd() throws {
        let destination = URL(fileURLWithPath: "/tmp/destination", isDirectory: true)
        var queue = TransferQueue<String>()
        queue.enqueue("first")
        let first = try XCTUnwrap(queue.startNext())
        queue.enqueue("second")
        queue.enqueue("removed")
        queue.remove(try XCTUnwrap(queue.waiting.last).id)
        XCTAssertNil(queue.startNext())
        queue.finish(title: "first", destination: destination, message: "failed", retry: "remaining")
        queue.retry(first.id)
        XCTAssertEqual(queue.startNext()?.request, "second")
        queue.finish(title: "second", destination: destination, message: "done", retry: nil)
        XCTAssertEqual(queue.startNext()?.request, "remaining")
        XCTAssertEqual(queue.results.map(\.title), ["second"])
    }

    func testCopyContinuesAfterAnItemFailsAndRetryExcludesPublishedItems() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let missing = root.appendingPathComponent("missing.txt")
        let source = root.appendingPathComponent("present.txt")
        try Data("present".utf8).write(to: source)
        let ledger = TransferLedger()
        let request = TransferRequest(source: .local([missing, source]), destination: destination, background: true)
        try await CopyConflict.copy([missing, source], to: destination, control: CopyControl(),
                                    resolve: { _, _ in .skip }, itemDone: { ledger.record($0, copied: $1) },
                                    itemFailed: { ledger.recordFailure($0, $1.localizedDescription) }, progress: { _ in })
        XCTAssertEqual(ledger.errors.count, 1)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: destination.path), ["present.txt"])
        XCTAssertEqual(request.remaining(excluding: Set(ledger.outcome.keys))?.names, ["missing.txt"])
    }
}
