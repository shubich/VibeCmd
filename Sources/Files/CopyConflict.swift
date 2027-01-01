import Foundation
import OSLog

public struct CopyConflict {
    public enum Decision: Sendable {
        case replace, replaceAll, keepBoth, keepBothAll, skip, skipAll
    }

    public typealias Resolve = @Sendable (_ target: URL, _ canReplace: Bool) async -> Decision

    private let resolve: Resolve
    private var remainingDecision: Decision?

    public init(resolve: @escaping Resolve) {
        self.resolve = resolve
    }

    public static func copy(_ sources: [URL], to directory: URL, control: CopyControl,
                            resolve: @escaping Resolve, undo: FileUndoLog? = nil,
                            itemDone: ((Int, Bool) -> Void)? = nil,
                            itemFailed: ((Int, Error) -> Void)? = nil,
                            progress: @escaping (FileCopyProgress) -> Void) async throws {
        let manager = FileManager.default
        var conflicts = CopyConflict(resolve: resolve)
        let staging = directory.appendingPathComponent(".VibeCmd-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer {
            do { try manager.removeItem(at: staging) }
            catch { Logger(subsystem: "local.vibecmd.app", category: "Files").error("Copy cleanup: \(error.localizedDescription)") }
        }
        for (index, source) in sources.enumerated() {
            var isFolder = false
            do {
                try await control.waitUntilRunning()
                let folder = staging.appendingPathComponent(String(index), isDirectory: true)
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                defer {
                    do { try manager.removeItem(at: folder) }
                    catch { Logger(subsystem: "local.vibecmd.app", category: "Files").error("Copy item cleanup: \(error.localizedDescription)") }
                }
                try FileAction.copy(folder).run([source], copyControl: control) { update in
                    isFolder = update.isFolder
                    if update.fraction != 1 {
                        progress(FileCopyProgress(index: index, fraction: update.fraction,
                                                  isFolder: isFolder, item: update.item))
                    }
                }
                let copied = try await conflicts.publish(folder.appendingPathComponent(source.lastPathComponent), to: directory,
                                                         source: source, control: control, undo: undo)
                itemDone?(index, copied)
            } catch {
                guard let itemFailed, !(error is CancellationError) else { throw error }
                itemFailed(index, error)
            }
            progress(FileCopyProgress(index: index, fraction: 1, isFolder: isFolder))
        }
    }

    public mutating func publish(_ staged: URL, to directory: URL, source: URL? = nil,
                                 control: CopyControl?, undo: FileUndoLog? = nil) async throws -> Bool {
        let manager = FileManager.default
        let target = directory.appendingPathComponent(staged.lastPathComponent)
        func checkpoint() async throws {
            try Task.checkCancellation()
            try await control?.waitUntilRunning()
        }
        try await checkpoint()
        let publisher = try undo.map { _ in try FileUndoStep.copyPublisher(for: staged) }
        func publish(to url: URL, replacing: Bool = false) throws {
            if let undo, let publisher {
                undo.append(try publisher(url, replacing))
            } else if replacing {
                _ = try manager.replaceItemAt(url, withItemAt: staged, backupItemName: nil, options: .usingNewMetadataOnly)
            } else {
                try manager.moveItem(at: staged, to: url)
            }
        }
        try await checkpoint()
        do {
            try publish(to: target)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            let canReplace = remainingDecision == nil || remainingDecision == .replace
                ? try Self.canReplace(target, source: source) : false
            let decision: Decision
            if let remainingDecision, remainingDecision != .replace || canReplace {
                decision = remainingDecision
            } else {
                decision = await resolve(target, canReplace)
            }
            try await checkpoint()
            switch decision {
            case .replace, .replaceAll:
                guard canReplace, try Self.canReplace(target, source: source) else { throw error }
                if decision == .replaceAll { remainingDecision = .replace }
                try publish(to: target, replacing: true)
            case .keepBoth, .keepBothAll:
                if case .keepBothAll = decision { remainingDecision = .keepBoth }
                let isDirectory = try staged.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let preserveExtension = isDirectory.isDirectory != true || isDirectory.isPackage == true
                let ext = preserveExtension ? staged.pathExtension : ""
                let stem = ext.isEmpty ? staged.lastPathComponent : staged.deletingPathExtension().lastPathComponent
                for number in 2... {
                    try await checkpoint()
                    let suffix = ext.isEmpty ? "" : ".\(ext)"
                    let candidate = directory.appendingPathComponent("\(stem) \(number)\(suffix)")
                    do {
                        try publish(to: candidate)
                        break
                    } catch let error as CocoaError where error.code == .fileWriteFileExists {
                        continue
                    }
                }
            case .skip, .skipAll:
                if case .skipAll = decision { remainingDecision = .skip }
                try manager.removeItem(at: staged)
                return false
            }
        }
        return true
    }

    private static func canReplace(_ target: URL, source: URL?) throws -> Bool {
        let target = URL(fileURLWithPath: target.path)
        let info = try target.resourceValues(forKeys: [.isDirectoryKey, .isVolumeKey, .fileResourceIdentifierKey])
        guard info.isVolume != true else { return false }
        guard let source else { return true }
        let sourceID = try source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        if let targetID = info.fileResourceIdentifier as? NSObject, targetID.isEqual(sourceID) { return false }
        if info.isDirectory == true {
            var relation = FileManager.URLRelationship.other
            try FileManager.default.getRelationship(&relation, ofDirectoryAt: target.resolvingSymlinksInPath(),
                                                    toItemAt: source.resolvingSymlinksInPath())
            return relation == .other
        }
        return target.resolvingSymlinksInPath().path != source.resolvingSymlinksInPath().path
    }
}
