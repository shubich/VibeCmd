import Darwin
import Foundation

public struct FileUndoStep: Sendable {
    private struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int
    }

    private struct Stamp: Equatable, Sendable {
        let identity: Identity
        let mode: mode_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init(_ url: URL) throws {
            var info = stat()
            guard url.path.withCString({ lstat($0, &info) }) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
            }
            identity = Identity(device: info.st_dev, inode: info.st_ino,
                                birthSeconds: info.st_birthtimespec.tv_sec, birthNanoseconds: info.st_birthtimespec.tv_nsec)
            mode = info.st_mode
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private struct Relocation: Sendable {
        let item: URL
        let original: URL
        let identity: Identity
        let parent: Identity

        func validate() throws {
            guard try Stamp(item).identity == identity else { throw changed(item) }
            guard try parentIdentity(of: original) == parent else { throw changed(original.deletingLastPathComponent()) }
        }

        func restore() throws {
            try validate()
            try FileManager.default.moveItem(at: item, to: original)
        }
    }

    private enum Change: Sendable {
        case rename(Relocation)
        case move(Relocation)
        case restoreTrash(Relocation)
        case trashAgain(Relocation)
        case copy(item: URL, snapshot: [String: Stamp], replaced: Relocation?)
        case restoreCopy(Relocation)
    }

    private let change: Change

    static func move(_ original: URL, using operation: () throws -> URL) throws -> Self {
        Self(change: .move(try relocate(original, using: operation)))
    }

    static func prepareRename(_ source: URL, to target: URL) throws -> Self {
        let relocation = Relocation(item: source, original: target, identity: try Stamp(source).identity,
                                    parent: try parentIdentity(of: target))
        return Self(change: .rename(relocation))
    }

    static func trashed(_ original: URL) throws -> Self {
        Self(change: .restoreTrash(try relocate(original) { try trash(original) }))
    }

    private static func relocate(_ original: URL, using operation: () throws -> URL) throws -> Relocation {
        let parent = try parentIdentity(of: original)
        let item = try operation()
        return Relocation(item: item, original: original, identity: try Stamp(item).identity, parent: parent)
    }

    static func trash(_ source: URL) throws -> URL {
        var url: NSURL?
        try FileManager.default.trashItem(at: source, resultingItemURL: &url)
        guard let url else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: source.path]) }
        return url as URL
    }

    static func copyPublisher(for staged: URL) throws -> (URL, Bool) throws -> Self {
        let snapshot = try snapshot(staged)
        return { target, replacing in
            let replaced = replacing ? try relocate(target) { try trash(target) } : nil
            do { try FileManager.default.moveItem(at: staged, to: target) }
            catch {
                if let replaced { try rollback(after: error) { try replaced.restore() } }
                throw error
            }
            return Self(change: .copy(item: target, snapshot: snapshot, replaced: replaced))
        }
    }

    public func undo() throws {
        _ = try reverse()
    }

    public func reverse() throws -> Self {
        let manager = FileManager.default
        switch change {
        case let .rename(relocation):
            try relocation.validate()
            guard renamex_np(relocation.item.path, relocation.original.path, UInt32(RENAME_EXCL)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                              userInfo: [NSFilePathErrorKey: relocation.original.path])
            }
            return Self(change: .rename(Relocation(item: relocation.original, original: relocation.item,
                                                    identity: relocation.identity, parent: relocation.parent)))
        case let .move(relocation):
            return try Self.move(relocation.item) {
                try relocation.restore()
                return relocation.original
            }
        case let .restoreTrash(relocation):
            try relocation.restore()
            return Self(change: .trashAgain(relocation))
        case let .trashAgain(relocation):
            guard try Stamp(relocation.original).identity == relocation.identity,
                  try Self.parentIdentity(of: relocation.original) == relocation.parent else {
                throw Self.changed(relocation.original)
            }
            return try Self.trashed(relocation.original)
        case let .restoreCopy(relocation):
            try relocation.validate()
            let snapshot = try Self.snapshot(relocation.item)
            try relocation.restore()
            return Self(change: .copy(item: relocation.original, snapshot: snapshot, replaced: nil))
        case let .copy(item, originalSnapshot, replaced):
            guard try Self.snapshot(item) == originalSnapshot else { throw Self.changed(item) }
            try replaced?.validate()
            let restoredSnapshot = try replaced.map { try Self.snapshot($0.item) }
            let removed = try Self.relocate(item) { try Self.trash(item) }
            if let replaced, let restoredSnapshot {
                do { try replaced.restore() }
                catch {
                    try Self.rollback(after: error) { try manager.moveItem(at: removed.item, to: item) }
                    throw error
                }
                return Self(change: .copy(item: item, snapshot: restoredSnapshot, replaced: removed))
            }
            return Self(change: .restoreCopy(removed))
        }
    }

    private static func parentIdentity(of item: URL) throws -> Identity {
        try Stamp(item.deletingLastPathComponent().resolvingSymlinksInPath()).identity
    }

    private static func snapshot(_ url: URL) throws -> [String: Stamp] {
        let root = try Stamp(url)
        var stamps = ["": root]
        guard root.mode & S_IFMT == S_IFDIR else { return stamps }
        var scanError: Error?
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [],
                                                        errorHandler: { _, error in scanError = error; return false })
        else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        for case let child as URL in items {
            let relative = child.pathComponents.suffix(items.level).joined(separator: "/")
            stamps[relative] = try Stamp(child)
        }
        if let scanError { throw scanError }
        return stamps
    }

    private static func changed(_ url: URL) -> NSError {
        NSError(domain: "VibeCmd.FileUndo", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "«\(url.lastPathComponent)» изменился после операции. Отмена не затронула его."
        ])
    }

    private static func rollback(after error: Error, _ restore: () throws -> Void) throws {
        do { try restore() }
        catch let restoreError {
            throw NSError(domain: "VibeCmd.FileUndo", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "\(error.localizedDescription)\nНе удалось вернуть объект из Корзины: \(restoreError.localizedDescription)"
            ])
        }
    }
}

public final class FileUndoLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [FileUndoStep] = []

    public init() {}

    public func append(_ step: FileUndoStep) {
        lock.withLock { entries.append(step) }
    }

    public var steps: [FileUndoStep] { lock.withLock { entries } }
}
