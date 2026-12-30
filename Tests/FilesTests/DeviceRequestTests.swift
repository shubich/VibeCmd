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
}
