import Foundation
import IOKit

enum AndroidMediaDevice {
    static func matches(vendor: Int, names: [String]) -> Bool {
        vendor != 0x05ac && names.contains { name in
            name.lowercased().split { !$0.isLetter && !$0.isNumber }.contains("android")
        }
    }

    static func usbProductNames(vendor: Int, product: Int) -> [String] {
        guard vendor > 0, product > 0 else { return [] }
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &devices)
                == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(devices) }
        var names: [String] = []
        while case let device = IOIteratorNext(devices), device != 0 {
            defer { IOObjectRelease(device) }
            func property(_ key: String) -> CFTypeRef? {
                IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            if (property("idVendor") as? NSNumber)?.intValue == vendor,
               (property("idProduct") as? NSNumber)?.intValue == product,
               let name = property("USB Product Name") as? String {
                names.append(name)
            }
        }
        return names
    }
}

struct DeviceMediaGrouping<Item> {
    enum Group: Hashable {
        case folder(String)
        case month(Date)
        case undated
        case format(String)
        case unknownFormat

        var title: String {
            switch self {
            case .folder(let name), .format(let name): name
            case .month(let date): date.formatted(.dateTime.month(.wide).year())
            case .undated: "Без даты"
            case .unknownFormat: "Неизвестный формат"
            }
        }

        var icon: String {
            switch self {
            case .folder: "folder"
            case .month, .undated: "calendar"
            case .format, .unknownFormat: "doc"
            }
        }
    }

    let usesFolders: Bool
    private var filesByPath: [[Group]: [Item]] = [:]
    private var childrenByPath: [[Group]: Set<Group>] = [:]

    init(_ items: [(item: Item, folders: [String], date: Date?)], calendar: Calendar = .current) {
        usesFolders = items.contains { !$0.folders.isEmpty }
        for entry in items {
            let path: [Group]
            if usesFolders {
                path = entry.folders.map(Group.folder)
            } else if let date = entry.date, let month = calendar.dateInterval(of: .month, for: date) {
                path = [.month(month.start)]
            } else {
                path = [.undated]
            }
            add(entry.item, at: path)
        }
    }

    init(formats items: [(item: Item, format: String?)]) {
        usesFolders = false
        for entry in items { add(entry.item, at: [entry.format.map(Group.format) ?? .unknownFormat]) }
    }

    private mutating func add(_ item: Item, at path: [Group]) {
        var parent: [Group] = []
        for child in path {
            childrenByPath[parent, default: []].insert(child)
            parent.append(child)
        }
        filesByPath[path, default: []].append(item)
    }

    func files(at path: [Group]) -> [Item] { filesByPath[path] ?? [] }

    func children(at path: [Group]) -> [Group] {
        (childrenByPath[path] ?? []).sorted {
            switch ($0, $1) {
            case (.folder(let lhs), .folder(let rhs)), (.format(let lhs), .format(let rhs)):
                lhs.localizedStandardCompare(rhs) == .orderedAscending
            case (.month(let lhs), .month(let rhs)): lhs > rhs
            case (.month, .undated), (.format, .unknownFormat): true
            default: false
            }
        }
    }

    func existingPath(_ path: [Group]) -> [Group] {
        var path = path
        while !path.isEmpty, filesByPath[path] == nil, childrenByPath[path] == nil { path.removeLast() }
        return path
    }
}
