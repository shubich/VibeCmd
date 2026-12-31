import Foundation
import Files

struct TransferQueue<Request> {
    struct Job: Identifiable {
        let id = UUID()
        let request: Request
    }

    struct Result: Identifiable {
        let id: UUID
        let title: String
        let destination: URL
        let message: String
        let retry: Request?
    }

    private(set) var active: Job?
    private(set) var waiting: [Job] = []
    private(set) var results: [Result] = []

    mutating func enqueue(_ request: Request) { waiting.append(Job(request: request)) }
    mutating func remove(_ id: UUID) { waiting.removeAll { $0.id == id } }
    mutating func clearResults() { results.removeAll() }
    mutating func removeResult(_ id: UUID) { results.removeAll { $0.id == id } }

    mutating func startNext() -> Job? {
        guard active == nil, !waiting.isEmpty else { return nil }
        let next = waiting.removeFirst()
        active = next
        return next
    }

    mutating func finish(title: String, destination: URL, message: String, retry: Request?) {
        guard let active else { return }
        results.insert(Result(id: active.id, title: title, destination: destination, message: message, retry: retry), at: 0)
        self.active = nil
    }

    mutating func retry(_ id: UUID) {
        guard let index = results.firstIndex(where: { $0.id == id }), let request = results[index].retry else { return }
        results.remove(at: index)
        enqueue(request)
    }
}

final class TransferLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var processed: [Int: Bool] = [:]
    private var failures: [Int: String] = [:]

    func record(_ index: Int, copied: Bool) { lock.withLock { processed[index] = copied } }
    var outcome: [Int: Bool] { lock.withLock { processed } }
    func recordFailure(_ index: Int, _ message: String) { lock.withLock { failures[index] = message } }
    var errors: [String] { lock.withLock { failures.sorted { $0.key < $1.key }.map(\.value) } }
}

struct TransferRequest {
    enum Source {
        case local([URL]), move([URL]), device([DeviceFile]), archive(ArchiveSelection, password: String?)
    }

    let source: Source
    let destination: URL
    let background: Bool

    var names: [String] {
        switch source {
        case .local(let urls), .move(let urls): urls.map(\.lastPathComponent)
        case .device(let files): files.map(\.name)
        case .archive(let selection, _): selection.entries.map(\.name)
        }
    }

    var moving: Bool { if case .move = source { true } else { false } }
    var fromDevice: Bool { if case .device = source { true } else { false } }
    var title: String { moving ? "Перемещение" : "Копирование" }
    var summary: String { names.count == 1 ? names[0] : "\(names.count) объектов" }

    func remaining(excluding done: Set<Int>) -> Self? {
        func remainingItems<T>(_ items: [T]) -> [T] {
            items.enumerated().compactMap { done.contains($0.offset) ? nil : $0.element }
        }
        guard done.count < names.count else { return nil }
        let pending: Source = switch source {
        case .local(let urls): .local(remainingItems(urls))
        case .move(let urls): .move(remainingItems(urls))
        case .device(let files): .device(remainingItems(files))
        // Never retain a password in the operations history.
        case .archive(let selection, _):
            .archive(ArchiveSelection(archive: selection.archive, entries: remainingItems(selection.entries)), password: nil)
        }
        return Self(source: pending, destination: destination, background: true)
    }
}
