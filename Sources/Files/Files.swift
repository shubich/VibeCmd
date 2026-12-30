import Foundation

public struct Entry: Identifiable, Hashable, Sendable, Codable {
    public let id: URL
    public let folder: Bool
    public let size: Int?
    public let modified: Date?
    public var name: String { id.lastPathComponent }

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

public enum FileAction: Sendable {
    case copy(URL), move(URL), rename(String), create(URL, String), trash

    private func child(_ name: String, in directory: URL) throws -> URL {
        guard !["", ".", ".."].contains(name), !name.contains("/"), !name.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    public func run(_ sources: [URL]) throws {
        let fm = FileManager.default
        if case let .create(directory, name) = self {
            try fm.createDirectory(at: child(name, in: directory), withIntermediateDirectories: false)
            return
        }
        for source in sources {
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
                    try fm.copyItem(at: source, to: target)
                } else {
                    try fm.moveItem(at: source, to: target)
                }
            case .rename(let name):
                try fm.moveItem(at: source, to: child(name, in: source.deletingLastPathComponent()))
            case .trash:
                try fm.trashItem(at: source, resultingItemURL: nil)
            case .create:
                break
            }
        }
    }
}
