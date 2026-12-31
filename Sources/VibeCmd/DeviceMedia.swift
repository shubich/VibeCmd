import SwiftUI
import ImageCaptureCore
import OSLog
import Files

struct DeviceFile: Identifiable {
    let file: ICCameraFile
    var id: ObjectIdentifier { ObjectIdentifier(file) }
    var name: String { file.name ?? file.originalFilename ?? "Без имени" }
    var format: String? {
        FileFormat.fromFilename(name) ?? file.originalFilename.flatMap(FileFormat.fromFilename)
    }

    var folders: [String] {
        var names: [String] = []
        var visited: Set<ObjectIdentifier> = []
        var parent = file.parentFolder
        while let folder = parent, visited.insert(ObjectIdentifier(folder)).inserted {
            if let name = folder.name, !name.isEmpty { names.append(name) }
            parent = folder.parentFolder
        }
        return names.reversed()
    }
}

struct DeviceCopyResult {
    var copied: Set<ObjectIdentifier> = []
    var skipped = 0
    var failures: [String] = []
}

struct DeviceRequestTimeout: LocalizedError {
    var errorDescription: String? { "Устройство перестало отвечать. Разблокируйте его или подключите заново." }
}

enum DeviceRequest {
    @MainActor
    static func wait<Value: Sendable>(
        idleTimeout: Duration,
        onProgress: ((Double?) -> Void)? = nil,
        start: (@escaping @Sendable (Result<Value, Error>) -> Void) -> Progress?
    ) async throws -> Value {
        try Task.checkCancellation()
        let (stream, reply) = AsyncThrowingStream<Value, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let progress = start { result in
            switch result {
            case .success(let value): reply.yield(value); reply.finish()
            case .failure(let error): reply.finish(throwing: error)
            }
        }
        let watchdog = Task {
            let clock = ContinuousClock()
            var lastProgress = progress?.completedUnitCount
            var deadline = clock.now.advanced(by: idleTimeout)
            let interval: Duration = onProgress == nil ? .seconds(1) : .milliseconds(100)
            while !Task.isCancelled {
                if let onProgress {
                    if let progress, progress.totalUnitCount > 0 {
                        onProgress(min(max(progress.fractionCompleted, 0), 0.99))
                    } else {
                        onProgress(nil)
                    }
                }
                do { try await Task.sleep(until: min(deadline, clock.now.advanced(by: interval)), clock: clock) }
                catch { return }
                let completed = progress?.completedUnitCount
                if completed != lastProgress {
                    lastProgress = completed
                    deadline = clock.now.advanced(by: idleTimeout)
                } else if clock.now >= deadline {
                    reply.finish(throwing: DeviceRequestTimeout())
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        do {
            var iterator = stream.makeAsyncIterator()
            let value = try await iterator.next()
            try Task.checkCancellation()
            guard let value else { throw CocoaError(.fileReadUnknown) }
            return value
        } catch {
            if error is DeviceRequestTimeout || error is CancellationError { progress?.cancel() }
            throw error
        }
    }
}

@MainActor @Observable
final class DeviceCatalog: NSObject {
    enum ViewMode: Hashable { case foldersOrMonths, format, all }

    private let browser = ICDeviceBrowser()
    private var closing: Set<ObjectIdentifier> = []
    private var visible = false
    private(set) var devices: [ICCameraDevice] = []
    private(set) var current: ICCameraDevice?
    private(set) var files: [DeviceFile] = []
    private(set) var groups: DeviceMediaGrouping<DeviceFile>?
    private(set) var formatGroups: DeviceMediaGrouping<DeviceFile>?
    var viewMode = ViewMode.foldersOrMonths
    var groupPath: [DeviceMediaGrouping<DeviceFile>.Group] = []
    private var isAndroid = false
    private(set) var ready = false
    private(set) var restricted = false
    private(set) var failure: String?
    private(set) var copyDestination: URL?

    func show() {
        visible = true
        failure = nil
        // Restarting discovery need not replay already attached devices.
        if !browser.isBrowsing {
            browser.delegate = self
            browser.browsedDeviceTypeMask = .camera
            browser.start()
        }
        openOnlyDevice()
    }

    private func openOnlyDevice() {
        if visible, copyDestination == nil, current == nil, devices.count == 1, let camera = devices.first { open(camera) }
    }

    func hide() {
        visible = false
        if copyDestination == nil { close() }
    }

    func open(_ camera: ICCameraDevice) {
        guard current !== camera else { return }
        close()
        failure = nil
        current = camera
        let vendor = Int(camera.usbVendorID)
        let names = [camera.name, camera.productKind].compactMap { $0 }
        isAndroid = AndroidMediaDevice.matches(vendor: vendor, names: names) || (vendor != 0x05ac &&
            AndroidMediaDevice.matches(vendor: vendor, names: AndroidMediaDevice.usbProductNames(
                vendor: vendor, product: Int(camera.usbProductID))))
        restricted = camera.isAccessRestrictedAppleDevice
        if !closing.contains(ObjectIdentifier(camera)) { beginSession(camera) }
    }

    private func beginSession(_ camera: ICCameraDevice) {
        camera.delegate = self
        camera.requestOpenSession()
    }

    private func close() {
        let camera = current
        resetSession()
        guard let camera else { return }
        let cameraID = ObjectIdentifier(camera)
        guard closing.insert(cameraID).inserted else { return }
        camera.requestCloseSession(options: nil) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.closing.remove(cameraID)
                if let current = self.current, ObjectIdentifier(current) == cameraID {
                    self.beginSession(current)
                }
                if let error {
                    Logger(subsystem: "local.vibecmd.app", category: "DeviceMedia").error("Session close: \(error.localizedDescription)")
                }
            }
        }
    }

    private func resetSession() {
        current?.delegate = nil
        current = nil
        ready = false
        restricted = false
        files = []
        groups = nil
        formatGroups = nil
        viewMode = .foldersOrMonths
        groupPath = []
        isAndroid = false
    }

    private func update(_ camera: ICCameraDevice) {
        guard ready, !restricted, current === camera else { return }
        files = (camera.mediaFiles ?? []).compactMap { ($0 as? ICCameraFile).map(DeviceFile.init) }
            .sorted { ($0.file.creationDate ?? .distantPast) > ($1.file.creationDate ?? .distantPast) }
        guard isAndroid else { return }
        var paths: [ObjectIdentifier: [String]] = [:]
        var visited: Set<ObjectIdentifier> = []
        func index(_ items: [ICCameraItem], at path: [String]) {
            for item in items where visited.insert(ObjectIdentifier(item)).inserted {
                if let folder = item as? ICCameraFolder {
                    let nested = folder.name.flatMap { $0.isEmpty ? nil : path + [$0] } ?? path
                    index(folder.contents ?? [], at: nested)
                } else if !path.isEmpty {
                    paths[ObjectIdentifier(item)] = path
                }
            }
        }
        index(camera.contents ?? [], at: [])
        groups = DeviceMediaGrouping(files.map { ($0, paths[$0.id] ?? $0.folders, $0.file.creationDate) })
        formatGroups = DeviceMediaGrouping(formats: files.map { ($0, $0.format) })
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        if let camera = device as? ICCameraDevice, !devices.contains(where: { $0 === camera }) {
            devices.append(camera)
        }
        if !moreComing { openOnlyDevice() }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        didRemove(device)
        if !moreGoing { openOnlyDevice() }
    }

    func didRemove(_ device: ICDevice) {
        devices.removeAll { $0 === device }
        if current === device {
            resetSession()
            failure = "Устройство отключено. Подключите его снова."
        }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        guard current === device, let error else { return }
        if (error as? ICReturn)?.code == .deviceIsPasscodeLocked {
            // Image Capture continues the session once the phone is unlocked.
            restricted = true
            return
        }
        close()
        failure = "Не удалось открыть устройство: \(error.localizedDescription). Разблокируйте его и разрешите доступ по USB."
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        guard current === device else { return }
        failure = error?.localizedDescription ?? "Подключение к устройству закрыто."
        resetSession()
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        guard current === device else { return }
        ready = true
        update(device)
    }

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        guard current === device, let camera = current else { return }
        restricted = false
        update(camera)
    }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        guard current === device else { return }
        restricted = true
        files = []
        groups = nil
        formatGroups = nil
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) { update(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) { update(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) { update(camera) }
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}

    func copy(_ items: [DeviceFile], to directory: URL, control: CopyControl? = nil,
              resolveConflict: @escaping CopyConflict.Resolve,
              undo: FileUndoLog,
              progress: ((FileCopyProgress) -> Void)? = nil) async throws -> DeviceCopyResult {
        guard copyDestination == nil else { throw CocoaError(.fileWriteUnknown) }
        guard let camera = current else { throw CocoaError(.fileReadNoSuchFile) }
        copyDestination = directory
        defer {
            copyDestination = nil
            if visible { openOnlyDevice() } else { close() }
        }
        let manager = FileManager.default
        let staging = directory.appendingPathComponent(".VibeCmd-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer {
            do { try manager.removeItem(at: staging) }
            catch { Logger(subsystem: "local.vibecmd.app", category: "DeviceMedia").error("Import cleanup: \(error.localizedDescription)") }
        }
        var result = DeviceCopyResult()
        var conflicts = CopyConflict(resolve: resolveConflict)
        for (index, item) in items.enumerated() {
            do {
                try await control?.waitUntilRunning()
                try Task.checkCancellation()
            } catch is CancellationError {
                break
            }
            do {
                progress?(FileCopyProgress(index: index, fraction: nil))
                try checkAccess(to: camera)
                let download = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try manager.createDirectory(at: download, withIntermediateDirectories: false)
                let file = try await downloadFile(item.file, to: download, onProgress: progress.map { report in
                    { report(FileCopyProgress(index: index, fraction: $0)) }
                })
                try Task.checkCancellation()
                if try await conflicts.publish(file, to: directory, control: control, undo: undo) {
                    result.copied.insert(item.id)
                } else {
                    result.skipped += 1
                }
                progress?(FileCopyProgress(index: index, fraction: 1))
            } catch where error is CancellationError || Task.isCancelled {
                camera.cancelDownload()
                break
            } catch {
                let detail = (error as? ICReturn)?.code == .downloadFailed
                    ? "Устройство не отдало файл по USB (−9934)."
                    : error.localizedDescription
                result.failures.append("\(item.name): \(detail)")
                if error is DeviceRequestTimeout {
                    camera.cancelDownload()
                    break
                }
            }
        }
        return result
    }

    private func downloadFile(_ file: ICCameraFile, to download: URL, onProgress: ((Double?) -> Void)?) async throws -> URL {
        let filename: String = try await DeviceRequest.wait(idleTimeout: .seconds(30), onProgress: onProgress) { complete in
            file.requestDownload(options: [
                .downloadsDirectoryURL: download,
                .overwrite: false,
                .deleteAfterSuccessfulDownload: false
            ]) { name, error in
                if let error { complete(.failure(error)) }
                else if let name { complete(.success(name)) }
                else { complete(.failure(CocoaError(.fileReadUnknown))) }
            }
        }
        guard !["", ".", ".."].contains(filename), !filename.contains("/"), !filename.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return download.appendingPathComponent(filename, isDirectory: false)
    }

    private func checkAccess(to camera: ICCameraDevice) throws {
        guard current === camera, !restricted else { throw CocoaError(.fileReadNoPermission) }
    }

}

// Image Capture delivers browser and camera delegate events on the main thread.
#if compiler(>=6.0)
extension DeviceCatalog: @preconcurrency ICDeviceBrowserDelegate, @preconcurrency ICCameraDeviceDelegate {}
#else
extension DeviceCatalog: ICDeviceBrowserDelegate, ICCameraDeviceDelegate {}
#endif

@MainActor
struct DeviceMediaView: View {
    private typealias GroupKey = DeviceMediaGrouping<DeviceFile>.Group

    private enum Row: Identifiable {
        enum ID: Hashable {
            case group(GroupKey)
            case file(ObjectIdentifier)
        }

        case group(GroupKey)
        case file(DeviceFile)

        var id: ID {
            switch self {
            case .group(let group): .group(group)
            case .file(let file): .file(file.id)
            }
        }
    }

    let catalog: DeviceCatalog
    @Binding var selection: Set<ObjectIdentifier>
    let activate: () -> Void
    @State private var thumbnail: NSImage?
    @State private var previewMessage = ""
    @State private var columnCustomization = TableColumnCustomization<Row>()
    private var appearance = FileAppearance()

    private var copying: Bool { catalog.copyDestination != nil }
    private var grouping: DeviceMediaGrouping<DeviceFile>? {
        switch catalog.viewMode {
        case .foldersOrMonths: catalog.groups
        case .format: catalog.formatGroups
        case .all: nil
        }
    }
    private var currentPath: [GroupKey] { grouping?.existingPath(catalog.groupPath) ?? [] }
    private var visibleFiles: [DeviceFile] { grouping?.files(at: currentPath) ?? catalog.files }
    private var preview: DeviceFile? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return visibleFiles.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Menu(catalog.current?.name ?? "Выбрать устройство") {
                ForEach(catalog.devices, id: \.self) { camera in
                    Button(camera.name ?? "Камера") { catalog.open(camera) }
                }
            }.disabled(catalog.devices.isEmpty || copying)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .onChange(of: catalog.current) { selection = [] }
        .onChange(of: catalog.restricted) { if catalog.restricted { selection = [] } }
        .onChange(of: visibleFiles.map(\.id), initial: true) { _, ids in selection.formIntersection(ids) }
        .onChange(of: appearance.showFileFormat, initial: true) { _, visible in
            columnCustomization[visibility: "format"] = visible ? .visible : .hidden
        }
        .task(id: preview?.id) { await loadThumbnail(preview) }
    }

    @ViewBuilder private var content: some View {
        if let failure = catalog.failure {
            ContentUnavailableView("Нет доступа к устройству", systemImage: "iphone.slash", description: Text(failure))
        } else if catalog.current == nil || catalog.restricted {
            ContentUnavailableView(catalog.restricted ? "Устройство заблокировано" : "Выберите устройство",
                                   systemImage: "iphone",
                                   description: Text("Подключите и разблокируйте устройство. На Android выберите «Передача файлов» в настройках USB. На iPhone или iPad подтвердите доверие к Mac."))
        } else if !catalog.ready {
            ProgressView("Загрузка списка… Если нужно, разблокируйте устройство и разрешите доступ по USB.")
        } else if catalog.files.isEmpty {
            ContentUnavailableView("Нет доступных фото и видео", systemImage: "photo.on.rectangle")
        } else {
            VStack(spacing: 8) {
                if let groups = catalog.groups { groupControls(usesFolders: groups.usesFolders) }
                mediaTable
                if preview != nil {
                    Group {
                        if let thumbnail {
                            Image(nsImage: thumbnail).resizable().scaledToFit()
                        } else {
                            Text(previewMessage).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                }
            }.disabled(copying)
        }
    }

    private func groupControls(usesFolders: Bool) -> some View {
        HStack(spacing: 8) {
            if !currentPath.isEmpty {
                Button("На уровень выше", systemImage: "chevron.left") {
                    navigate(to: Array(currentPath.dropLast()))
                }.labelStyle(.iconOnly).help("На уровень выше")
                Text(currentPath.map(\.title).joined(separator: " / "))
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Picker("Вид медиатеки", selection: Binding(
                get: { catalog.viewMode },
                set: { catalog.viewMode = $0; navigate(to: []) }
            )) {
                Text(usesFolders ? "Папки" : "По месяцам").tag(DeviceCatalog.ViewMode.foldersOrMonths)
                Text("По формату").tag(DeviceCatalog.ViewMode.format)
                Text("Все файлы").tag(DeviceCatalog.ViewMode.all)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }

    private var mediaTable: some View {
        let path = currentPath
        let folders = (grouping?.children(at: path) ?? []).map(Row.group)
        return Table(folders + visibleFiles.map(Row.file), selection: Binding(
            get: { Set(selection.map(Row.ID.file)) },
            set: { ids in
                selection = Set(ids.compactMap { if case .file(let id) = $0 { id } else { nil } })
                if !selection.isEmpty { activate() }
            }
        ), columnCustomization: $columnCustomization) {
            TableColumn("Имя") { row in
                switch row {
                case .group(let group):
                    Button {
                        navigate(to: path + [group])
                    } label: {
                        HStack {
                            Label(group.title, systemImage: group.icon)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                case .file(let item):
                    Text(appearance.showFileFormat ? FileFormat.basename(item.name) : item.name)
                        .help(item.name)
                }
            }.width(min: 100, ideal: 180)
            TableColumn("Формат") { row in
                if case .file(let item) = row { Text(item.format ?? "—") }
            }
            .width(70)
            .customizationID("format")
            .defaultVisibility(.hidden)
            .disabledCustomizationBehavior(.visibility)
            TableColumn("Дата") { row in
                if case .file(let item) = row, let date = item.file.creationDate {
                    Text(date, format: .dateTime.day().month().year())
                }
            }.width(95)
            TableColumn("Размер") { row in
                if case .file(let item) = row {
                    Text(ByteCountFormatter.string(fromByteCount: item.file.fileSize, countStyle: .file))
                }
            }.width(85)
        }
    }

    private func navigate(to path: [GroupKey]) {
        catalog.groupPath = path
        selection = []
        activate()
    }

    private func loadThumbnail(_ item: DeviceFile?) async {
        thumbnail = nil
        previewMessage = "Загрузка миниатюры…"
        guard let item else { return }
        do {
            let data: Data? = try await DeviceRequest.wait(idleTimeout: .seconds(5)) { complete in
                item.file.requestThumbnailData(options: nil) { data, error in
                    if let error { complete(.failure(error)) }
                    else { complete(.success(data)) }
                }
                return nil
            }
            thumbnail = data.flatMap(NSImage.init(data:))
            if thumbnail == nil { previewMessage = "Миниатюра недоступна." }
        } catch {
            guard !Task.isCancelled else { return }
            previewMessage = error is DeviceRequestTimeout
                ? "Устройство не ответило на запрос миниатюры."
                : "Миниатюра недоступна через USB."
        }
    }
}
