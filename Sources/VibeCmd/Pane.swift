import SwiftUI
import Files

enum Order: String, CaseIterable {
    case name = "Имя", size = "Размер", date = "Изменён"
}

@MainActor @Observable
final class Pane {
    var location: URL
    var entries: [Entry] = []
    var selection = Set<URL>()
    var grid: Bool
    var hidden = false
    var loading = false
    var error: String?
    var search = ""
    var order = Order.name
    var ascending = true
    var back: [URL] = []
    var forward: [URL] = []
    private var request = UUID()
    private let key: String

    init(_ key: String, grid: Bool) {
        self.key = key
        location = UserDefaults.standard.url(forKey: key) ?? FileManager.default.homeDirectoryForCurrentUser
        self.grid = grid
    }

    var visible: [Entry] {
        entries.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted { a, b in
                if a.folder != b.folder { return a.folder }
                let (lhs, rhs) = ascending ? (a, b) : (b, a)
                if order == .size, lhs.size != rhs.size { return (lhs.size ?? -1) < (rhs.size ?? -1) }
                if order == .date, lhs.modified != rhs.modified {
                    return (lhs.modified ?? .distantPast) < (rhs.modified ?? .distantPast)
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    var selected: [Entry] { entries.filter { selection.contains($0.id) } }

    enum Direction { case normal, previous, next }

    func load(_ destination: URL? = nil, direction: Direction = .normal) {
        let url = destination ?? location
        let token = UUID()
        request = token
        loading = true
        error = nil
        let read = Task.detached(priority: .userInitiated) { [hidden] in
            try Entry.read(url, hidden: hidden)
        }
        Task {
            defer { if request == token { loading = false } }
            do {
                let result = try await read.value
                guard token == request else { return }
                if url != location {
                    switch direction {
                    case .normal: back.append(location); forward.removeAll()
                    case .previous: back.removeLast(); forward.append(location)
                    case .next: forward.removeLast(); back.append(location)
                    }
                    location = url
                    UserDefaults.standard.set(url, forKey: key)
                    search = ""
                    selection.removeAll()
                }
                entries = result
                selection.formIntersection(result.map(\.id))
            } catch {
                guard token == request else { return }
                if url == location {
                    entries = []
                    selection.removeAll()
                }
                self.error = "\(url.path): \(error.localizedDescription)"
            }
        }
    }
}
