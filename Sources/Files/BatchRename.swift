import Darwin
import Foundation

public enum BatchRename {
    public struct Numbering: Sendable {
        private let start: UInt32
        private let step: UInt32
        private let digits: UInt8

        public init(start: UInt32, step: UInt32, digits: UInt8) {
            self.start = start
            self.step = step
            self.digits = digits
        }

        fileprivate func value(at index: Int) -> String {
            let value = String(UInt64(start) + UInt64(step) * UInt64(index))
            return String(repeating: "0", count: max(0, Int(digits) - value.count)) + value
        }
    }

    public enum NamePart: Sendable {
        case original
        case text(String)
        case number(Numbering)
    }

    public struct NameFormatting: Sendable {
        public enum LetterCase: Sendable {
            case unchanged, lower, upper
        }

        public var trimExtraSpaces: Bool
        public var letterCase: LetterCase
        public var hyphenateSpaces: Bool

        public init(trimExtraSpaces: Bool = false, letterCase: LetterCase = .unchanged,
                    hyphenateSpaces: Bool = false) {
            self.trimExtraSpaces = trimExtraSpaces
            self.letterCase = letterCase
            self.hyphenateSpaces = hyphenateSpaces
        }

        fileprivate func apply(to name: String) -> String {
            var result = trimExtraSpaces ? name.split(whereSeparator: \.isWhitespace).joined(separator: " ") : name
            switch letterCase {
            case .unchanged: break
            case .lower: result = result.lowercased()
            case .upper: result = result.uppercased()
            }
            return hyphenateSpaces ? result.replacingOccurrences(of: " ", with: "-") : result
        }
    }

    public enum Rule: Sendable {
        case compose([NamePart], formatting: NameFormatting = .init())
        case replace(String, with: String)
        case number(prefix: String)
        case date

        public func name(for entry: Entry, index: Int, count: Int, date: String?) -> String {
            let base = entry.nameWithoutExtension
            let suffix = String(entry.name.dropFirst(base.count))
            let name: String
            switch self {
            case let .compose(parts, formatting):
                let composed = parts.map { part in
                    switch part {
                    case .original: base
                    case let .text(text): text
                    case let .number(numbering): numbering.value(at: index)
                    }
                }.joined()
                name = formatting.apply(to: composed)
                guard !name.isEmpty else { return "" }
            case let .replace(search, replacement):
                name = search.isEmpty ? base : base.replacingOccurrences(of: search, with: replacement)
            case let .number(prefix):
                let number = String(index + 1)
                name = prefix + String(repeating: "0", count: max(2, String(count).count) - number.count)
                    + number + " " + base
            case .date:
                guard let date else { return entry.name }
                name = "\(date) \(base)"
            }
            return name + suffix
        }
    }

    public struct Change: Sendable {
        public let source: URL
        public let name: String

        public init(source: URL, name: String) {
            self.source = source
            self.name = name
        }

        var changed: Bool { !source.lastPathComponent.utf8.elementsEqual(name.utf8) }
        var target: URL { source.deletingLastPathComponent().appendingPathComponent(name) }
    }

    public struct Directory: Sendable {
        private let namesByKey: [String: [String]]
        private let caseSensitive: Bool

        public init(_ url: URL) throws {
            let sensitive = try url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames == true
            caseSensitive = sensitive
            let entries = try FileManager.default.contentsOfDirectory(atPath: url.path)
            namesByKey = Dictionary(grouping: entries) { Self.key($0, caseSensitive: sensitive) }
        }

        private static func key(_ name: String, caseSensitive: Bool) -> String {
            caseSensitive ? name : name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }

        public func problems(_ changes: [Change]) -> [Int: String] {
            func key(_ name: String) -> String { Self.key(name, caseSensitive: caseSensitive) }
            let proposed = Dictionary(grouping: changes.filter(\.changed), by: { key($0.name) })
            var problems: [Int: String] = [:]
            for (index, change) in changes.enumerated() where change.changed {
                let name = change.name
                let targetKey = key(name)
                let sourceName = change.source.lastPathComponent
                if ["", ".", ".."].contains(name) || name.contains("/") || name.contains("\0") {
                    problems[index] = "Недопустимое имя «\(name)»."
                } else if namesByKey[targetKey]?.contains(where: { !$0.utf8.elementsEqual(sourceName.utf8) }) == true {
                    problems[index] = "Имя «\(name)» уже занято."
                } else if (proposed[targetKey]?.count ?? 0) > 1 {
                    problems[index] = "Имя «\(name)» повторяется в списке."
                }
            }
            return problems
        }
    }

    public static func run(_ changes: [Change], undo: FileUndoLog) throws {
        guard let parent = changes.first?.source.deletingLastPathComponent(),
              changes.allSatisfy({ $0.source.deletingLastPathComponent() == parent }) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let pending = changes.filter(\.changed)
        let directory = try Directory(parent)
        if let conflict = directory.problems(pending).min(by: { $0.key < $1.key })?.value {
            throw NSError(domain: "VibeCmd.BatchRename", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: conflict])
        }
        // Validate the whole batch before changing anything; a later race still cannot overwrite a file.
        let steps = try pending.map { try FileUndoStep.prepareRename($0.source, to: $0.target) }
        for step in steps { undo.append(try step.reverse()) }
    }
}
