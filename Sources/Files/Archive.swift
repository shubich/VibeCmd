import CArchive
import Foundation

public enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip, rar, sevenZip = "7z", tar

    public static var rarExecutable: URL? {
        ["/opt/homebrew/bin/rar", "/usr/local/bin/rar"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}

public enum Compression: Int, CaseIterable, Sendable {
    case store = 0, fast = 1, normal = 5, high = 7, maximum = 9
}

private struct ArchiveError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private enum ArchiveReader {
    static func visit(_ url: URL, password: String? = nil,
                      process: (OpaquePointer, OpaquePointer, String, [Substring]) throws -> Int32) throws {
        guard let reader = archive_read_new() else { throw ArchiveError("Не удалось открыть архив.") }
        defer { archive_read_free(reader) }
        func check(_ status: Int32) throws {
            if status != 0 {
                throw ArchiveError(archive_error_string(reader).map { String(cString: $0) }
                    ?? "Не удалось прочитать архив (\(status)).")
            }
        }
        try check(archive_read_support_format_zip(reader))
        try check(archive_read_support_format_7zip(reader))
        try check(archive_read_support_format_rar(reader))
        try check(archive_read_support_format_rar5(reader))
        try check(archive_read_support_format_tar(reader))
        if let password, !password.isEmpty {
            try check(archive_read_add_passphrase(reader, password))
        }
        try check(archive_read_open_filename(reader, url.path, 64 * 1024))
        while true {
            try Task.checkCancellation()
            var header: OpaquePointer?
            let status = archive_read_next_header(reader, &header)
            if status == 1 { break }
            try check(status)
            guard let header, let name = archive_entry_pathname_utf8(header) ?? archive_entry_pathname(header),
                  let path = String(validatingUTF8: name) else { throw CocoaError(.fileReadInvalidFileName) }
            let parts = path.split(separator: "/").filter { $0 != "." }
            guard !path.hasPrefix("/"), !parts.contains("..") else {
                throw ArchiveError("Архив содержит путь за пределами корневой папки.")
            }
            try check(process(reader, header, path, parts))
        }
    }
}

public struct ArchiveIndex: Sendable {
    public let root: URL
    private var children: [String: [String: Entry]] = [:]
    private var encrypted: Set<URL> = []

    public init(_ url: URL) throws {
        root = url
        children[url.path] = [:]
        try ArchiveReader.visit(url) { reader, header, path, parts in
            var parent = url
            for (index, part) in parts.enumerated() {
                let leaf = index == parts.count - 1
                let folder = !leaf || path.hasSuffix("/") || archive_entry_filetype(header) == S_IFDIR
                let key = String(part)
                let child = parent.appendingPathComponent(key, isDirectory: folder)
                let previous = children[parent.path]?[key]
                if previous == nil || (leaf && (folder || previous?.folder == false)) {
                    let size = !folder && archive_entry_size_is_set(header) != 0
                        ? Int(exactly: archive_entry_size(header)) : nil
                    let date = leaf && archive_entry_mtime_is_set(header) != 0
                        ? Date(timeIntervalSince1970: Double(archive_entry_mtime(header))) : nil
                    children[parent.path, default: [:]][key] = Entry(id: child, folder: folder, size: size, modified: date)
                }
                if folder && children[child.path] == nil { children[child.path] = [:] }
                if leaf && !folder && archive_entry_is_encrypted(header) == 1 { encrypted.insert(child) }
                parent = child
            }
            return archive_read_data_skip(reader)
        }
    }

    public func entries(at directory: URL, hidden: Bool) throws -> [Entry] {
        guard let contents = children[directory.path] else { throw CocoaError(.fileReadNoSuchFile) }
        return contents.values.filter { hidden || !$0.name.hasPrefix(".") }
    }

    public func needsPassword(for entry: Entry) -> Bool { encrypted.contains(entry.id) }
}

private func publishArchiveOutput(at target: URL, build: (URL) throws -> Void) throws {
    let fm = FileManager.default
    guard !fm.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
    let directory = target.deletingLastPathComponent().resolvingSymlinksInPath()
    let staging = directory.appendingPathComponent(".VibeCmd-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer {
        do { try fm.removeItem(at: staging) }
        catch { NSLog("VibeCmd: не удалось удалить временную папку: %@", error.localizedDescription) }
    }
    let output = staging.appendingPathComponent(target.lastPathComponent, isDirectory: target.hasDirectoryPath)
    try build(output)
    guard renamex_np(output.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

public enum ArchiveExtraction {
    public static func extract(_ archive: URL, to target: URL, password: String? = nil) throws {
        try publishArchiveOutput(at: target) { output in
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            try unpack(archive, into: output, password: password) { $0 }
        }
    }

    static func unpack(_ archive: URL, into output: URL, password: String?,
                       destination: ([Substring]) throws -> [Substring]?) throws {
        // Foundation can shorten /private/var to /var, which libarchive sees as a symlink.
        guard let resolved = realpath(output.path, nil) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { free(resolved) }
        let root = String(cString: resolved)
        let flags = ARCHIVE_EXTRACT_NO_OVERWRITE | ARCHIVE_EXTRACT_TIME |
            ARCHIVE_EXTRACT_SECURE_SYMLINKS | ARCHIVE_EXTRACT_SECURE_NODOTDOT
        try ArchiveReader.visit(archive, password: password) { reader, header, path, original in
            guard let parts = try destination(original) else { return archive_read_data_skip(reader) }
            let type = archive_entry_filetype(header)
            guard archive_entry_symlink(header) == nil, archive_entry_hardlink(header) == nil,
                  type == S_IFDIR || type == S_IFREG else {
                throw ArchiveError("Распаковка ссылок и специальных файлов не поддерживается: \(path)")
            }
            if parts.isEmpty && type == S_IFDIR { return archive_read_data_skip(reader) }
            guard !parts.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
            let pathOnDisk = root + "/" + parts.joined(separator: "/")
            if type == S_IFREG && FileManager.default.fileExists(atPath: pathOnDisk) {
                throw ArchiveError("Повторяющееся имя в архиве: \(path)")
            }
            archive_entry_copy_pathname(header, pathOnDisk)
            return archive_read_extract(reader, header, Int32(flags))
        }
    }
}

public struct ArchiveSelection: Sendable {
    public let archive: URL
    public let entries: [Entry]

    public init(archive: URL, entries: [Entry]) {
        self.archive = archive
        self.entries = entries
    }

    public func copy(to directory: URL, password: String?, control: CopyControl,
                     resolve: @escaping CopyConflict.Resolve, undo: FileUndoLog,
                     itemDone: ((Int, Bool) -> Void)? = nil,
                     itemFailed: ((Int, Error) -> Void)? = nil,
                     progress: (FileCopyProgress) -> Void) async throws {
        let staged = try materialize(in: directory, password: password, control: control)
        defer { withExtendedLifetime(staged) {} }
        var conflicts = CopyConflict(resolve: resolve)
        for (index, item) in staged.items.enumerated() {
            progress(.init(index: index, fraction: nil))
            do {
                let copied = try await conflicts.publish(item, to: directory, source: archive, control: control, undo: undo)
                itemDone?(index, copied)
            } catch {
                guard let itemFailed, !(error is CancellationError) else { throw error }
                itemFailed(index, error)
            }
            progress(.init(index: index, fraction: 1))
        }
    }

    public func materialize(in directory: URL, password: String?, control: CopyControl? = nil) throws -> Materialized {
        let root = archive.pathComponents
        let parents = Set(entries.map { $0.id.deletingLastPathComponent().path })
        guard !entries.isEmpty, parents.count == 1,
              entries.allSatisfy({ $0.id.pathComponents.starts(with: root) && $0.id.pathComponents.count > root.count })
        else { throw ArchiveError("Проверьте выбранные объекты в архиве.") }
        let parent = entries[0].id.pathComponents.dropLast().dropFirst(root.count).map { $0[...] }
        let selected = Dictionary(grouping: entries, by: \.name)
        guard selected.count == entries.count else { throw ArchiveError("Повторяющиеся имена в выборе.") }
        let staged = try Materialized(directory: directory, entries: entries)
        try ArchiveExtraction.unpack(archive, into: staged.directory, password: password) { parts in
            try control?.checkpoint()
            let suffix = parts.dropFirst(parent.count)
            guard parts.starts(with: parent), let first = suffix.first,
                  let entry = selected[String(first)]?.first, entry.folder || suffix.count == 1 else { return nil }
            return Array(suffix)
        }
        for (entry, item) in zip(entries, staged.items) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory),
                  isDirectory.boolValue == entry.folder else {
                throw ArchiveError("Объект «\(item.lastPathComponent)» отсутствует или изменился в архиве.")
            }
        }
        return staged
    }

    public final class Materialized: Sendable {
        fileprivate let directory: URL
        public let items: [URL]

        fileprivate init(directory: URL, entries: [Entry]) throws {
            let staging = directory.appendingPathComponent(".VibeCmd-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            self.directory = staging
            items = entries.map { staging.appendingPathComponent($0.name, isDirectory: $0.folder) }
        }

        deinit {
            do { try FileManager.default.removeItem(at: directory) }
            catch { NSLog("VibeCmd: не удалось удалить временную папку: %@", error.localizedDescription) }
        }
    }
}

public struct ArchiveJob: Sendable {
    let sources: [URL]
    let target: URL
    let format: ArchiveFormat
    let level: Compression
    let password: String?

    public init(sources: [URL], target: URL, format: ArchiveFormat, level: Compression, password: String?) {
        self.sources = sources
        self.target = target
        self.format = format
        self.level = level
        self.password = password
    }

    public func run() throws {
        let fm = FileManager.default
        let directory = target.deletingLastPathComponent().resolvingSymlinksInPath()
        guard let parent = sources.first?.deletingLastPathComponent(),
              sources.allSatisfy({ $0.deletingLastPathComponent() == parent }),
              target.pathExtension.lowercased() == format.rawValue else {
            throw ArchiveError("Проверьте выбранные файлы и путь к архиву.")
        }
        if let password, format != .zip || password.isEmpty || password.contains("\0") {
            throw ArchiveError("Для защиты паролем выберите ZIP и введите непустой пароль.")
        }
        for source in sources {
            guard try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
            var relation = FileManager.URLRelationship.other
            try fm.getRelationship(&relation, ofDirectoryAt: source.resolvingSymlinksInPath(), toItemAt: directory)
            guard relation == .other else { throw ArchiveError("Нельзя сохранить архив внутри архивируемой папки.") }
        }

        try publishArchiveOutput(at: target) { output in
            if format == .rar {
                try writeRAR(output, parent: parent)
            } else {
                try writeArchive(output)
            }
        }
    }

    private func writeRAR(_ output: URL, parent: URL) throws {
        guard let executable = ArchiveFormat.rarExecutable else {
            throw ArchiveError("Для создания RAR установите утилиту rar в /usr/local/bin или /opt/homebrew/bin.")
        }
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = parent
        let strength: [Compression: Int] = [.store: 0, .fast: 1, .normal: 3, .high: 4, .maximum: 5]
        process.arguments = ["a", "-cfg-", "-ol", "-m\(strength[level]!)", "--", output.path]
            + sources.map { "./" + $0.lastPathComponent }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ArchiveError("RAR: ошибка \(process.terminationStatus). \(message)")
        }
    }

    private func check(_ status: Int32, _ handle: OpaquePointer) throws {
        guard status == 0 else {
            throw ArchiveError(archive_error_string(handle).map { String(cString: $0) } ?? "Ошибка архивации (\(status)).")
        }
    }

    private func writeArchive(_ output: URL) throws {
        guard let writer = archive_write_new() else { throw ArchiveError("Не удалось создать архив.") }
        defer { archive_write_free(writer) }
        switch format {
        case .tar: try check(archive_write_set_format_pax_restricted(writer), writer)
        case .sevenZip: try check(archive_write_set_format_7zip(writer), writer)
        case .zip: try check(archive_write_set_format_zip(writer), writer)
        case .rar: throw ArchiveError("RAR требует внешней утилиты.")
        }
        if format != .tar {
            let option = level == .store ? "compression=store" : "compression-level=\(level.rawValue)"
            try check(archive_write_set_options(writer, option), writer)
        }
        if let password {
            try check(archive_write_set_options(writer, "zip:encryption=aes256"), writer)
            try check(archive_write_set_passphrase(writer, password), writer)
        }
        try check(archive_write_open_filename(writer, output.path), writer)
        var buffer = [UInt8](repeating: 0, count: 128 * 1024)
        for source in sources {
            try append(source, to: writer, buffer: &buffer)
        }
        try check(archive_write_close(writer), writer)
    }

    private func append(_ source: URL, to writer: OpaquePointer, buffer: inout [UInt8]) throws {
        guard let reader = archive_read_disk_new() else { throw ArchiveError("Не удалось открыть файл.") }
        defer { archive_read_free(reader) }
        try check(archive_read_disk_set_symlink_physical(reader), reader)
        try check(archive_read_disk_open(reader, source.path), reader)
        while true {
            var entry: OpaquePointer?
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break } // ARCHIVE_EOF
            try check(status, reader)
            guard let entry, let path = archive_entry_pathname(entry) else { throw CocoaError(.fileReadInvalidFileName) }
            if archive_read_disk_can_descend(reader) != 0 {
                try check(archive_read_disk_descend(reader), reader)
            }
            let absolute = String(cString: path)
            guard absolute == source.path || absolute.hasPrefix(source.path + "/") else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            archive_entry_copy_pathname(entry, source.lastPathComponent + absolute.dropFirst(source.path.count))
            try check(archive_write_header(writer, entry), writer)
            try buffer.withUnsafeMutableBytes { bytes in
                while true {
                    let count = archive_read_data(reader, bytes.baseAddress, bytes.count)
                    if count == 0 { break }
                    if count < 0 { try check(Int32(count), reader) }
                    guard archive_write_data(writer, bytes.baseAddress, count) == count else {
                        throw ArchiveError("Не удалось записать данные: \(source.lastPathComponent)")
                    }
                }
            }
            try check(archive_write_finish_entry(writer), writer)
        }
    }
}
