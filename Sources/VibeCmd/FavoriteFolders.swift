import SwiftUI

@MainActor @Observable
final class FavoriteFolders {
    private static let key = "favoriteFolderPaths"
    private let defaults: UserDefaults
    private(set) var paths: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paths = defaults.stringArray(forKey: Self.key) ?? []
    }

    func contains(_ folder: URL) -> Bool { paths.contains(folder.standardizedFileURL.path) }

    func toggle(_ folder: URL) {
        let path = folder.standardizedFileURL.path
        if paths.contains(path) {
            remove(path)
        } else {
            paths.append(path)
            save()
        }
    }

    func remove(_ path: String) {
        paths.removeAll { $0 == path }
        save()
    }

    private func save() { defaults.set(paths, forKey: Self.key) }
}
