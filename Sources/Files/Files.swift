import Darwin
import Foundation
import OSLog

public struct Entry: Identifiable, Hashable, Sendable, Codable {
    public let id: URL
    public let folder: Bool
    public let size: Int?
    public let modified: Date?
    public var name: String { id.lastPathComponent }
    public var format: String? { folder ? nil : FileFormat.fromFilename(name) }
    public var nameWithoutExtension: String { folder ? name : FileFormat.basename(name) }

    public func directoryForNavigation() throws -> URL? {
        if folder { return id }
        guard try id.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true else { return nil }
        let target = id.resolvingSymlinksInPath()
        let values = try target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values.isDirectory == true && values.isPackage != true ? target : nil
    }

    public static func read(_ directory: URL, hidden: Bool) throws -> [Entry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: hidden ? [] : .skipsHiddenFiles)
        return try urls.map { url in
            let values = try url.resourceValues(forKeys: keys)
            let folder = values.isDirectory == true && values.isPackage != true
            return Entry(id: url, folder: folder, size: folder ? nil : values.fileSize,
                         modified: values.contentModificationDate)
        }
    }

    public static func childCount(in directory: URL) async throws -> Int {
        try Task.checkCancellation()
        return try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [], options: []).count
    }
}

extension Entry {
    public init(directory: URL) {
        self.init(id: directory, folder: true, size: nil, modified: nil)
    }
}

public enum FileFormat {
    public static func basename(_ filename: String) -> String {
        let path = filename as NSString
        return path.pathExtension.isEmpty ? filename : path.deletingPathExtension
    }

    public static func fromFilename(_ filename: String) -> String? {
        let suffix = (filename as NSString).pathExtension.uppercased()
        switch suffix {
        case "": return nil
        case "JPG", "JPEG": return "JPEG"
        default: return suffix
        }
    }
}

public struct FolderSize: Sendable {
    public let bytes: Int
    public let incomplete: Bool

    public static func calculate(at directory: URL) async throws -> FolderSize {
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var incomplete = false
        guard let items = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in
                incomplete = true
                return !Task.isCancelled
            }
        ) else { throw CocoaError(.fileReadUnknown) }

        var bytes = 0
        while let url = items.nextObject() as? URL {
            try Task.checkCancellation()
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
                guard let size = values.fileSize else {
                    incomplete = true
                    continue
                }
                let (total, overflow) = bytes.addingReportingOverflow(size)
                if overflow { throw CocoaError(.fileReadTooLarge) }
                bytes = total
            } catch let error as CocoaError where error.code != .fileReadTooLarge {
                incomplete = true
            }
        }
        try Task.checkCancellation()
        return FolderSize(bytes: bytes, incomplete: incomplete)
    }
}

public struct FileCopyProgress: Sendable {
    public let index: Int
    public let fraction: Double?

    public init(index: Int, fraction: Double?) {
        self.index = index
        self.fraction = fraction
    }
}

public final class CopyControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false

    public init() {}

    public var isPaused: Bool { condition.withLock { paused } }

    public func setPaused(_ value: Bool) {
        condition.withLock {
            paused = value
            if !paused { condition.broadcast() }
        }
    }

    public func cancel() {
        condition.withLock {
            cancelled = true
            condition.broadcast()
        }
    }

    func checkpoint() throws {
        try condition.withLock {
            while paused && !cancelled { condition.wait() }
            if cancelled { throw CancellationError() }
        }
    }

    public func waitUntilRunning() async throws {
        while true {
            try Task.checkCancellation()
            let isPaused = try condition.withLock {
                if cancelled { throw CancellationError() }
                return paused
            }
            guard isPaused else { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

public enum FileAction: Sendable {
    case copy(URL), move(URL), rename(String), create(URL, String), trash
    case createText(URL, String)

    private func child(_ name: String, in directory: URL) throws -> URL {
        guard !["", ".", ".."].contains(name), !name.contains("/"), !name.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    public func run(_ sources: [URL], copyControl: CopyControl? = nil,
                    undo: FileUndoLog? = nil,
                    copyProgress: ((FileCopyProgress) -> Void)? = nil) throws {
        let fm = FileManager.default
        switch self {
        case let .create(directory, name):
            try fm.createDirectory(at: child(name, in: directory), withIntermediateDirectories: false)
            return
        case let .createText(directory, name):
            let file = try child(name, in: directory)
            let target = name.lowercased().hasSuffix(".txt") ? file : file.appendingPathExtension("txt")
            try Data().write(to: target, options: .withoutOverwriting)
            return
        default:
            break
        }
        for (index, source) in sources.enumerated() {
            if case .copy = self { try copyControl?.checkpoint() }
            switch self {
            case .copy(let directory), .move(let directory):
                var relationship = FileManager.URLRelationship.other
                if try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    try fm.getRelationship(&relationship, ofDirectoryAt: source.resolvingSymlinksInPath(),
                                           toItemAt: directory.resolvingSymlinksInPath())
                    guard relationship == .other else {
                        throw NSError(domain: "VibeCmd", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: "Нельзя поместить папку внутрь неё самой."
                        ])
                    }
                }
                let target = try child(source.lastPathComponent, in: directory)
                if case .copy = self {
                    if copyProgress != nil || copyControl != nil {
                        try copyWithProgress(source, to: target, control: copyControl) {
                            copyProgress?(FileCopyProgress(index: index, fraction: $0))
                        }
                    } else {
                        try fm.copyItem(at: source, to: target)
                    }
                } else if let undo {
                    undo.append(try .move(source) {
                        try fm.moveItem(at: source, to: target)
                        return target
                    })
                } else {
                    try fm.moveItem(at: source, to: target)
                }
            case .rename(let name):
                try fm.moveItem(at: source, to: child(name, in: source.deletingLastPathComponent()))
            case .trash:
                if let undo {
                    undo.append(try .trashed(source))
                } else {
                    try fm.trashItem(at: source, resultingItemURL: nil)
                }
            case .create, .createText:
                break
            }
        }
    }

    private func copyWithProgress(_ source: URL, to target: URL, control: CopyControl?,
                                  report: @escaping (Double?) -> Void) throws {
        let fm = FileManager.default
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        if values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size > 0 {
            report(0)
            let staging = target.deletingLastPathComponent()
                .appendingPathComponent(".VibeCmd-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer {
                do { try fm.removeItem(at: staging) }
                catch { Logger(subsystem: "local.vibecmd.app", category: "Files").error("Copy cleanup: \(error.localizedDescription)") }
            }
            let temporary = staging.appendingPathComponent(target.lastPathComponent)
            try NativeFileCopy.run(source, to: temporary, size: size, control: control, report: report)
            try control?.checkpoint()
            try fm.moveItem(at: temporary, to: target)
        } else {
            report(nil)
            try control?.checkpoint()
            try fm.copyItem(at: source, to: target)
        }
        report(1)
    }
}

private final class NativeFileCopy {
    private let size: Int
    private let control: CopyControl?
    private let report: (Double?) -> Void
    private var lastUpdate = ContinuousClock.now

    private init(size: Int, control: CopyControl?, report: @escaping (Double?) -> Void) {
        self.size = size
        self.control = control
        self.report = report
    }

    static func run(_ source: URL, to target: URL, size: Int, control: CopyControl?,
                    report: @escaping (Double?) -> Void) throws {
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }
        let context = NativeFileCopy(size: size, control: control, report: report)
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            if stage == COPYFILE_ERR { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, let context {
                let copy = Unmanaged<NativeFileCopy>.fromOpaque(context).takeUnretainedValue()
                do { try copy.control?.checkpoint() }
                catch { return COPYFILE_QUIT }
                copy.update(state)
            }
            return COPYFILE_CONTINUE
        }
        try control?.checkpoint()
        try withExtendedLifetime(context) {
            guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self)) == 0,
                  copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque()) == 0,
                  copyfile(source.path, target.path, state, UInt32(COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_EXCL | COPYFILE_NOFOLLOW)) == 0 else {
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                if code == .ECANCELED { throw CancellationError() }
                throw POSIXError(code)
            }
        }
    }

    private func update(_ state: copyfile_state_t?) {
        let now = ContinuousClock.now
        guard lastUpdate.duration(to: now) >= .milliseconds(100) else { return }
        var bytes: off_t = 0
        guard copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &bytes) == 0 else { return }
        lastUpdate = now
        report(min(Double(bytes) / Double(size), 0.99))
    }
}
