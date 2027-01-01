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
    public struct Item: Sendable {
        public let path: String
        public let fraction: Double

        public init(path: String, fraction: Double) {
            self.path = path
            self.fraction = fraction
        }
    }

    public let index: Int
    public let fraction: Double?
    public let isFolder: Bool
    public let item: Item?

    public init(index: Int, fraction: Double?, isFolder: Bool = false, item: Item? = nil) {
        self.index = index
        self.fraction = fraction
        self.isFolder = isFolder
        self.item = item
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
                        try copyWithProgress(source, to: target, control: copyControl) { fraction, isFolder, item in
                            copyProgress?(FileCopyProgress(index: index, fraction: fraction, isFolder: isFolder, item: item))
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
                                  progress: @escaping (Double?, Bool, FileCopyProgress.Item?) -> Void) throws {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let values = try source.resourceValues(forKeys: keys)
        let recursive = values.isDirectory == true && values.isSymbolicLink != true
        func report(_ fraction: Double?, _ item: FileCopyProgress.Item?) {
            progress(fraction, recursive, item)
        }
        if recursive || (values.isRegularFile == true && values.isSymbolicLink != true) {
            var size = Double(values.fileSize ?? 0)
            if recursive {
                report(nil, nil)
                size = 0
                var enumerationError: Error?
                guard let entries = fm.enumerator(at: source, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                    enumerationError = error
                    return false
                }) else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: source.path]) }
                for case let entry as URL in entries {
                    try control?.checkpoint()
                    let info = try entry.resourceValues(forKeys: keys)
                    if info.isRegularFile == true && info.isSymbolicLink != true { size += Double(info.fileSize ?? 0) }
                }
                if let enumerationError { throw enumerationError }
            }
            report(size > 0 ? 0 : nil, nil)
            let staging = target.deletingLastPathComponent()
                .appendingPathComponent(".VibeCmd-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer {
                do { try fm.removeItem(at: staging) }
                catch { Logger(subsystem: "local.vibecmd.app", category: "Files").error("Copy cleanup: \(error.localizedDescription)") }
            }
            let temporary = staging.appendingPathComponent(target.lastPathComponent)
            try NativeFileCopy.run(source, to: temporary, size: size, recursive: recursive, control: control, report: report)
            try control?.checkpoint()
            try fm.moveItem(at: temporary, to: target)
        } else {
            report(nil, nil)
            try control?.checkpoint()
            try fm.copyItem(at: source, to: target)
        }
        report(1, nil)
    }
}

private final class NativeFileCopy {
    private let size: Double
    private let control: CopyControl?
    private let report: (Double?, FileCopyProgress.Item?) -> Void
    private let folderPrefix: String?
    private var currentFile: (path: String, size: Double)?
    private var lastUpdate: ContinuousClock.Instant?
    private var finishedBytes: Double = 0
    private var cancelled = false

    private init(size: Double, folderPrefix: String?, control: CopyControl?,
                 report: @escaping (Double?, FileCopyProgress.Item?) -> Void) {
        self.size = size
        self.folderPrefix = folderPrefix
        self.control = control
        self.report = report
    }

    static func run(_ source: URL, to target: URL, size: Double, recursive: Bool, control: CopyControl?,
                    report: @escaping (Double?, FileCopyProgress.Item?) -> Void) throws {
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }
        let context = NativeFileCopy(size: size, folderPrefix: recursive ? source.path + "/" : nil,
                                     control: control, report: report)
        let callback: copyfile_callback_t = { what, stage, state, source, _, context in
            if stage == COPYFILE_ERR { return COPYFILE_QUIT }
            guard let context else { return COPYFILE_CONTINUE }
            let copy = Unmanaged<NativeFileCopy>.fromOpaque(context).takeUnretainedValue()
            do { try copy.control?.checkpoint() }
            catch {
                copy.cancelled = true
                return COPYFILE_QUIT
            }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var bytes: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &bytes) == 0 {
                    copy.update(bytes: Double(bytes))
                }
            } else if what == COPYFILE_RECURSE_FILE {
                if stage == COPYFILE_START, let source { copy.startFile(source) }
                if stage == COPYFILE_FINISH, let file = copy.currentFile {
                    // Cloned files may complete without a data callback.
                    copy.finishedBytes += file.size
                    copy.emit(bytes: 0, item: .init(path: file.path, fraction: 1))
                    copy.currentFile = nil
                }
            }
            return COPYFILE_CONTINUE
        }
        try control?.checkpoint()
        let flags = COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_EXCL | COPYFILE_NOFOLLOW | (recursive ? COPYFILE_RECURSIVE : 0)
        try withExtendedLifetime(context) {
            guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self)) == 0,
                  copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque()) == 0,
                  copyfile(source.path, target.path, state, UInt32(flags)) == 0 else {
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                if context.cancelled || code == .ECANCELED { throw CancellationError() }
                throw POSIXError(code)
            }
        }
    }

    private func update(bytes: Double) {
        let now = ContinuousClock.now
        if let lastUpdate, lastUpdate.duration(to: now) < .milliseconds(100) { return }
        lastUpdate = now
        let item = currentFile.map {
            FileCopyProgress.Item(path: $0.path, fraction: $0.size > 0 ? min(bytes / $0.size, 0.99) : 0)
        }
        emit(bytes: bytes, item: item)
    }

    private func startFile(_ source: UnsafePointer<CChar>) {
        guard let folderPrefix else { return }
        var info = stat()
        guard lstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
        let path = String(cString: source)
        let relative = path.hasPrefix(folderPrefix) ? String(path.dropFirst(folderPrefix.count)) : (path as NSString).lastPathComponent
        currentFile = (relative, Double(info.st_size))
        lastUpdate = nil
        emit(bytes: 0, item: .init(path: relative, fraction: 0))
    }

    private func emit(bytes: Double, item: FileCopyProgress.Item?) {
        report(size > 0 ? min((finishedBytes + bytes) / size, 0.99) : nil, item)
    }
}
