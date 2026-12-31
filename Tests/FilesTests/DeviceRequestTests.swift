import XCTest
@testable import VibeCmd

final class DeviceRequestTests: XCTestCase {
    @MainActor
    func testTimeoutCancelsTransferAndIgnoresLateReply() async throws {
        let progress = Progress(totalUnitCount: 10)
        var reply: (@Sendable (Result<Int, Error>) -> Void)?
        do {
            let _: Int = try await DeviceRequest.wait(idleTimeout: .milliseconds(20)) {
                reply = $0
                return progress
            }
            XCTFail("The missing device reply should time out")
        } catch is DeviceRequestTimeout {
            XCTAssertTrue(progress.isCancelled)
        }
        let late = try XCTUnwrap(reply)
        late(.success(1))
    }

    @MainActor
    func testProgressExtendsDeadline() async throws {
        let progress = Progress(totalUnitCount: 5)
        let value: Int = try await DeviceRequest.wait(idleTimeout: .milliseconds(110)) { complete in
            Task {
                do {
                    for count in 1...5 {
                        try await Task.sleep(for: .milliseconds(30))
                        progress.completedUnitCount = Int64(count)
                    }
                    complete(.success(5))
                } catch { complete(.failure(error)) }
            }
            return progress
        }
        XCTAssertEqual(value, 5)
        XCTAssertFalse(progress.isCancelled)
    }

    @MainActor
    func testDownloadReportsFractionWhileWaitingForReply() async throws {
        let progress = Progress(totalUnitCount: 10)
        progress.completedUnitCount = 4
        var reply: (@Sendable (Result<Int, Error>) -> Void)?
        let value: Int = try await DeviceRequest.wait(idleTimeout: .seconds(1), onProgress: { fraction in
            XCTAssertEqual(fraction, 0.4)
            reply?(.success(4))
        }) {
            reply = $0
            return progress
        }
        XCTAssertEqual(value, 4)
    }

    @MainActor
    func testCancellingDownloadStopsWaitingAndCancelsNativeProgress() async {
        let progress = Progress(totalUnitCount: 10)
        let (started, notification) = AsyncStream<Void>.makeStream()
        let download = Task {
            let _: Int = try await DeviceRequest.wait(idleTimeout: .seconds(1)) { _ in
                notification.yield(())
                notification.finish()
                return progress
            }
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        download.cancel()
        do {
            try await download.value
            XCTFail("Cancelled downloads should not succeed")
        } catch {
            XCTAssertTrue(error is CancellationError)
            XCTAssertTrue(progress.isCancelled)
        }
    }
}
