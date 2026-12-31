import SwiftUI
import ImageCaptureCore
import OSLog
import Files

struct DeviceFile: Identifiable {
    let file: ICCameraFile
    var id: ObjectIdentifier { ObjectIdentifier(file) }
    var name: String { file.name ?? file.originalFilename ?? "Без имени" }
}

struct DeviceCopyResult {
    var copied: Set<ObjectIdentifier> = []
    var failures: [String] = []
}

struct DeviceRequestTimeout: LocalizedError {
    var errorDescription: String? { "Устройство перестало отвечать. Разблокируйте iPhone или подключите его заново." }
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
    private let browser = ICDeviceBrowser()
    private var closing: Set<ObjectIdentifier> = []
    private var visible = false
    private(set) var devices: [ICCameraDevice] = []
    private(set) var current: ICCameraDevice?
    private(set) var files: [DeviceFile] = []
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
    }

    private func update(_ camera: ICCameraDevice) {
        guard ready, !restricted, current === camera else { return }
        files = (camera.mediaFiles ?? []).compactMap { ($0 as? ICCameraFile).map(DeviceFile.init) }
            .sorted { ($0.file.creationDate ?? .distantPast) > ($1.file.creationDate ?? .distantPast) }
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
        failure = "Не удалось открыть устройство: \(error.localizedDescription). Разблокируйте его и подтвердите доверие к Mac."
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
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) { update(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) { update(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) { update(camera) }
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}

    func copy(_ items: [DeviceFile], to directory: URL, control: CopyControl? = nil,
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
        for (index, item) in items.enumerated() {
            do {
                while control?.isPaused == true { try await Task.sleep(for: .milliseconds(100)) }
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
                try FileAction.move(directory).run([file])
                result.copied.insert(item.id)
                progress?(FileCopyProgress(index: index, fraction: 1))
            } catch where Task.isCancelled {
                camera.cancelDownload()
                break
            } catch {
                let detail = (error as? ICReturn)?.code == .downloadFailed
                    ? "iPhone не отдал файл по USB (−9934)."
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
    let catalog: DeviceCatalog
    @Binding var selection: Set<ObjectIdentifier>
    let activate: () -> Void
    @State private var thumbnail: NSImage?
    @State private var previewMessage = ""

    private var copying: Bool { catalog.copyDestination != nil }
    private var preview: DeviceFile? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return catalog.files.first { $0.id == id }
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
        .task(id: preview?.id) { await loadThumbnail(preview) }
    }

    @ViewBuilder private var content: some View {
        if let failure = catalog.failure {
            ContentUnavailableView("Нет доступа к устройству", systemImage: "iphone.slash", description: Text(failure))
        } else if catalog.current == nil || catalog.restricted {
            ContentUnavailableView(catalog.restricted ? "Устройство заблокировано" : "Выберите устройство",
                                   systemImage: "iphone",
                                   description: Text("Подключите iPhone или iPad по USB, разблокируйте его и подтвердите «Доверять этому компьютеру?»."))
        } else if !catalog.ready {
            ProgressView("Загрузка списка… Если нужно, разблокируйте устройство и подтвердите доверие к Mac.")
        } else if catalog.files.isEmpty {
            ContentUnavailableView("Нет доступных фото и видео", systemImage: "photo.on.rectangle")
        } else {
            VStack(spacing: 8) {
                Table(catalog.files, selection: Binding(
                    get: { selection },
                    set: { selection = $0; if !$0.isEmpty { activate() } }
                )) {
                    TableColumn("Имя", value: \.name).width(min: 100, ideal: 180)
                    TableColumn("Дата") { item in
                        if let date = item.file.creationDate { Text(date, format: .dateTime.day().month().year()) }
                    }.width(95)
                    TableColumn("Размер") { item in
                        Text(ByteCountFormatter.string(fromByteCount: item.file.fileSize, countStyle: .file))
                    }.width(85)
                }
                .background(DeviceTableActivation(activate: activate).allowsHitTesting(false))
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

private struct DeviceTableActivation: NSViewRepresentable {
    let activate: () -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.activate = activate }

    final class Surface: NSView {
        var activate: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            // Clicking an already selected native table row need not update its selection binding.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                if let self, let window = self.window, event.window === window,
                   self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.activate?()
                }
                return event
            }
        }
    }
}
