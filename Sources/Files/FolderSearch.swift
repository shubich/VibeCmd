import Foundation

public struct FolderSearch: Sendable {
    public let root: URL
    public let hidden: Bool
    public let name: String
    public let format: String
    public let minBytes: Int?
    public let maxBytes: Int?
    public let modifiedFrom: Date?
    public let modifiedBefore: Date?

    public init(root: URL, hidden: Bool, name: String, format: String, minBytes: Int? = nil, maxBytes: Int? = nil,
                modifiedFrom: Date? = nil, modifiedBefore: Date? = nil) {
        self.root = root
        self.hidden = hidden
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = format.trimmingCharacters(in: .whitespacesAndNewlines)
        self.format = ext.hasPrefix(".") ? String(ext.dropFirst()) : ext
        self.minBytes = minBytes
        self.maxBytes = maxBytes
        self.modifiedFrom = modifiedFrom
        self.modifiedBefore = modifiedBefore
    }

    public struct Result: Sendable {
        public let matches: [Entry]
        public let limited: Bool
        public let errors: Int
        public let firstError: String?
    }

    public static let limit = 1000

    public func run() throws -> Result {
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: root.path])
        }
        let expectedFormat = format.isEmpty ? nil : FileFormat.fromFilename("file.\(format)")
        var errors = 0
        var firstError: String?
        var rootError: Error?
        func report(_ url: URL, _ error: Error) {
            errors += 1
            if firstError == nil { firstError = "\(url.path): \(error.localizedDescription)" }
        }
        let canonicalRoot = root.resolvingSymlinksInPath()
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !hidden { options.insert(.skipsHiddenFiles) }
        guard let walker = FileManager.default.enumerator(at: canonicalRoot, includingPropertiesForKeys: Array(keys),
                                                          options: options, errorHandler: { url, error in
            if url.resolvingSymlinksInPath().path == canonicalRoot.path {
                rootError = error
                return false
            }
            report(url, error)
            return !Task.isCancelled
        }) else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: root.path]) }

        var matches: [Entry] = []
        var limited = false
        for case let url as URL in walker {
            try Task.checkCancellation()
            let filename = url.lastPathComponent
            guard name.isEmpty || filename.localizedStandardContains(name) else { continue }
            let info: URLResourceValues
            do { info = try url.resourceValues(forKeys: keys) }
            catch { report(url, error); continue }
            guard info.isSymbolicLink != true else { continue }
            let folder = info.isDirectory == true && info.isPackage != true
            if let expectedFormat, folder || FileFormat.fromFilename(filename) != expectedFormat { continue }
            let size = folder ? nil : info.fileSize
            if let minBytes, !(size.map { $0 >= minBytes } ?? false) { continue }
            if let maxBytes, !(size.map { $0 <= maxBytes } ?? false) { continue }
            let date = info.contentModificationDate
            if let modifiedFrom, !(date.map { $0 >= modifiedFrom } ?? false) { continue }
            if let modifiedBefore, !(date.map { $0 < modifiedBefore } ?? false) { continue }
            if matches.count == Self.limit { limited = true; break }
            matches.append(Entry(id: url, folder: folder, size: size, modified: date))
        }
        try Task.checkCancellation()
        if let rootError { throw rootError }
        matches.sort { $0.id.path.localizedStandardCompare($1.id.path) == .orderedAscending }
        return Result(matches: matches, limited: limited, errors: errors, firstError: firstError)
    }
}
