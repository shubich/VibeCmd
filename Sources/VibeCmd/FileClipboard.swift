import AppKit

@MainActor
struct FileClipboard {
    struct Contents: Sendable {
        let urls: [URL]
        let changeCount: Int
        let cut: Bool
    }

    private var cutChangeCount: Int?

    mutating func write(_ urls: [URL], cut: Bool, to board: NSPasteboard = .general) throws {
        cutChangeCount = nil
        board.clearContents()
        guard board.writeObjects(urls.map { $0 as NSURL }) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Не удалось поместить файлы в буфер обмена."
            ])
        }
        if cut { cutChangeCount = board.changeCount }
    }

    func read(from board: NSPasteboard = .general) -> Contents? {
        let count = board.changeCount
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var seen = Set<URL>()
        let files = urls.filter { $0.isFileURL && seen.insert($0.standardizedFileURL).inserted }
        guard !files.isEmpty, count == board.changeCount else { return nil }
        return Contents(urls: files, changeCount: count, cut: cutChangeCount == count)
    }

    mutating func finishMove(_ contents: Contents, remaining: [URL], on board: NSPasteboard = .general) throws {
        guard contents.cut, contents.changeCount == board.changeCount, remaining.count < contents.urls.count else { return }
        if remaining.isEmpty {
            cutChangeCount = nil
            board.clearContents()
        } else {
            try write(remaining, cut: true, to: board)
        }
    }
}
