import SwiftUI
import Files

enum Order: String, CaseIterable {
    case name = "Имя", format = "Формат", size = "Размер", date = "Изменён"
}

@MainActor @Observable
final class Pane {
    var location: URL
    private(set) var entries: [Entry] = []
    private var byURL: [URL: Entry] = [:]
    private(set) var visible: [Entry] = []
    var selection = Set<URL>()
    private var anchor: URL?
    private var cursor: URL?
    var grid: Bool {
        didSet { defaults.set(grid, forKey: "\(key).grid") }
    }
    @ObservationIgnored var gridColumns = 1
    var hidden = false
    var loading = false
    var error: String?
    private(set) var offlineFolder: URL?
    var search = "" {
        didSet {
            filter()
            if !selection.isEmpty { selection.formIntersection(visible.map(\.id)) }
        }
    }
    private(set) var order = Order.name
    private(set) var ascending = true
    struct Place {
        let url: URL
        let archive: URL?
    }
    private(set) var back: [Place] = []
    private(set) var forward: [Place] = []
    private var archiveIndex: ArchiveIndex?
    var readOnly: Bool { archiveIndex != nil }
    var archiveRoot: URL? { archiveIndex?.root }
    func archiveNeedsPassword(for entry: Entry) -> Bool { archiveIndex?.needsPassword(for: entry) == true }
    private var pendingRead: Task<([Entry], [URL: Entry], ArchiveIndex?), Error>?
    private var request = UUID()
    private var hasRequestedLoad = false
    private let key: String
    private let defaults: UserDefaults
    private let home: URL

    init(_ key: String, grid: Bool, defaults: UserDefaults = .standard,
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.key = key
        self.defaults = defaults
        self.home = home
        location = Self.savedFolder(in: defaults, key: key) ?? home
        self.grid = defaults.object(forKey: "\(key).grid") == nil ? grid : defaults.bool(forKey: "\(key).grid")
    }

    func sort(by field: Order) {
        ascending = order == field ? !ascending : field == .name || field == .format
        order = field
        entries = Self.sorted(entries, by: order, ascending: ascending)
        filter()
    }

    private func filter() {
        visible = search.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    nonisolated private static func sorted(_ entries: [Entry], by order: Order, ascending: Bool) -> [Entry] {
        entries.sorted { a, b in
            if a.folder != b.folder { return a.folder }
            let (lhs, rhs) = ascending ? (a, b) : (b, a)
            if order == .format {
                switch (lhs.format, rhs.format) {
                case let (left?, right?) where left != right:
                    return left.localizedStandardCompare(right) == .orderedAscending
                case (_?, nil): return ascending
                case (nil, _?): return !ascending
                default: break
                }
            }
            if order == .size, lhs.size != rhs.size { return (lhs.size ?? -1) < (rhs.size ?? -1) }
            if order == .date, lhs.modified != rhs.modified {
                return (lhs.modified ?? .distantPast) < (rhs.modified ?? .distantPast)
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    var selected: [Entry] {
        if selection.count <= 1 { return selection.compactMap { byURL[$0] } }
        return entries.filter { selection.contains($0.id) }
    }

    func select(_ id: URL, extending: Bool = false, toggling: Bool = false) {
        if extending, let anchor, let start = visible.firstIndex(where: { $0.id == anchor }),
           let end = visible.firstIndex(where: { $0.id == id }) {
            let range = visible[min(start, end)...max(start, end)].map(\.id)
            if toggling { selection.formUnion(range) } else { selection = Set(range) }
        } else {
            if toggling { selection.formSymmetricDifference([id]) } else { selection = [id] }
            anchor = id
        }
        cursor = id
    }

    func selectContext(_ id: URL) {
        if !selection.contains(id) { select(id) }
    }

    func selectAllVisible() {
        replaceSelection(Set(visible.map(\.id)))
    }

    func entry(for id: URL) -> Entry? { byURL[id] }

    var selectedArchive: URL? {
        guard !readOnly, selection.count == 1, let item = selected.first, !item.folder,
              ArchiveFormat(rawValue: item.id.pathExtension.lowercased()) != nil else { return nil }
        return item.id
    }

    func replaceSelection(_ ids: Set<URL>) {
        guard selection != ids || ids.isEmpty else { return }
        selection = ids
        anchor = ids.isEmpty ? nil : visible.first { ids.contains($0.id) }?.id
        cursor = anchor
    }

    func moveCursor(by delta: Int, extending: Bool) -> URL? {
        guard !visible.isEmpty else { return nil }
        let current = visible.firstIndex { $0.id == cursor }
        let index = min(visible.count - 1, max(0, current.map { $0 + delta } ?? 0))
        let id = visible[index].id
        select(id, extending: extending)
        return id
    }

    enum Direction { case normal, previous, next }

    func navigate(_ direction: Direction) {
        guard let place = direction == .previous ? back.last : forward.last else { return }
        load(place.url, direction: direction, archive: place.archive)
    }

    func volumeDidUnmount(_ volume: URL) {
        let mount = volume.standardizedFileURL
        let parent = mount.deletingLastPathComponent()
        let current = location.standardizedFileURL.path
        if Self.isWithin(location, volume: mount) {
            if let saved = Self.savedFolder(in: defaults, key: key), Self.isWithin(saved, volume: mount) {
                offlineFolder = saved
            }
            load(parent, mode: .fallback)
        } else if current == parent.path {
            if !loading { load() }
        }
    }

    func volumeDidMount(_ volume: URL) {
        if !loading, let offlineFolder, Self.isWithin(offlineFolder, volume: volume) { retryOfflineFolder() }
    }

    private static func isWithin(_ folder: URL, volume: URL) -> Bool {
        folder.standardizedFileURL.pathComponents.starts(with: volume.standardizedFileURL.pathComponents)
    }

    private static func savedFolder(in defaults: UserDefaults, key: String) -> URL? {
        defaults.url(forKey: key).map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    func restore() {
        guard !hasRequestedLoad else { return }
        load(location, mode: .restore)
    }

    func refreshIfIdle() {
        guard !loading else { return }
        if hasRequestedLoad { load() }
        else { restore() }
    }

    func retryOfflineFolder() {
        if let offlineFolder { load(offlineFolder, mode: .restore) }
    }

    private enum LoadMode { case normal, restore, fallback }

    func load(_ destination: URL? = nil, direction: Direction = .normal, archive: URL? = nil, revealing item: URL? = nil) {
        load(destination, direction: direction, archive: archive, revealing: item, mode: .normal)
    }

    private func load(_ destination: URL?, direction: Direction = .normal, archive: URL? = nil,
                      revealing item: URL? = nil, mode: LoadMode) {
        hasRequestedLoad = true
        let url = destination ?? location
        let current = archiveIndex?.root
        let inside = current.map { url.path == $0.path || url.path.hasPrefix($0.path + "/") } ?? false
        let root = archive ?? (direction == .normal && inside ? current : nil)
        let cached = destination != nil && root == current ? archiveIndex : nil
        let token = UUID()
        request = token
        pendingRead?.cancel()
        loading = true
        error = nil
        let field = order
        let directionAscending = ascending
        let read = Task.detached(priority: .userInitiated) { [hidden] in
            let archive = try cached ?? root.map { try ArchiveIndex($0) }
            let items = try archive?.entries(at: url, hidden: hidden) ?? Entry.read(url, hidden: hidden)
            return (Self.sorted(items, by: field, ascending: directionAscending),
                    Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }), archive)
        }
        pendingRead = read
        Task {
            defer { if request == token { loading = false; pendingRead = nil } }
            do {
                let (result, index, archive) = try await read.value
                guard token == request else { return }
                var folderToSelect: URL?
                if url != location {
                    let old = Place(url: location, archive: current)
                    if old.url.deletingLastPathComponent().standardizedFileURL.path == url.standardizedFileURL.path {
                        folderToSelect = result.first { $0.folder && $0.name == old.url.lastPathComponent }?.id
                    }
                    if mode == .normal || (mode == .restore && offlineFolder != nil) {
                        switch direction {
                        case .normal: back.append(old); forward.removeAll()
                        case .previous: back.removeLast(); forward.append(old)
                        case .next: forward.removeLast(); back.append(old)
                        }
                    }
                    location = url
                    search = ""
                    selection.removeAll()
                    anchor = nil
                    cursor = nil
                }
                if destination != nil, archive == nil, mode != .fallback {
                    defaults.set(url, forKey: key)
                    offlineFolder = nil
                }
                archiveIndex = archive
                byURL = index
                entries = field == order && directionAscending == ascending
                    ? result : Self.sorted(result, by: order, ascending: ascending)
                if item != nil { search = "" }
                filter()
                selection.formIntersection(index.keys)
                if let item = item ?? folderToSelect, let entry = result.first(where: { $0.name == item.lastPathComponent }) {
                    select(entry.id)
                }
            } catch {
                guard token == request else { return }
                if mode == .restore, url.standardizedFileURL.path != home.standardizedFileURL.path {
                    offlineFolder = url
                    if url == location {
                        load(home, mode: .fallback)
                        return
                    }
                }
                if url == location {
                    entries = []
                    visible = []
                    byURL = [:]
                    selection.removeAll()
                }
                self.error = "\(url.path): \(error.localizedDescription)"
            }
        }
    }
}
