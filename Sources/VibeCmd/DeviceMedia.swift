import SwiftUI
import ImageCaptureCore
import OSLog
import Files

struct DeviceFile: Identifiable {
    let file: ICCameraFile
    var id: ObjectIdentifier { ObjectIdentifier(file) }
    var name: String { file.name ?? file.originalFilename ?? "Без имени" }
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
    var copyFailure: String?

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

    func copy(_ items: [DeviceFile], to directory: URL) async throws {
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
        for item in items {
            guard current === camera, !restricted else { throw CocoaError(.fileReadNoPermission) }
            let filename: String = try await withCheckedThrowingContinuation { continuation in
                _ = item.file.requestDownload(options: [
                    .downloadsDirectoryURL: staging,
                    .overwrite: false,
                    .deleteAfterSuccessfulDownload: false
                ]) { filename, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let filename { continuation.resume(returning: filename) }
                    else { continuation.resume(throwing: CocoaError(.fileReadUnknown)) }
                }
            }
            guard !["", ".", ".."].contains(filename), !filename.contains("/"), !filename.contains("\0") else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            try FileAction.move(directory).run([staging.appendingPathComponent(filename, isDirectory: false)])
        }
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
    let destination: URL?
    let catalog: DeviceCatalog
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var selection: Set<ObjectIdentifier> = []
    @State private var thumbnail: NSImage?
    @State private var previewMessage = ""

    private var copying: Bool { catalog.copyDestination != nil }
    private var selected: [DeviceFile] { catalog.files.filter { selection.contains($0.id) } }
    private var preview: DeviceFile? { selection.count == 1 ? selected.first : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Menu(catalog.current?.name ?? "Выбрать устройство") {
                ForEach(catalog.devices, id: \.self) { camera in
                    Button(camera.name ?? "Камера") { catalog.open(camera) }
                }
            }.disabled(catalog.devices.isEmpty || copying)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text(destination.map { "По умолчанию: \($0.path)" } ?? "Папку можно выбрать при копировании.")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if copying { ProgressView().controlSize(.small) }
                Button("Закрыть") { dismissWindow(id: "device-media") }.keyboardShortcut(.cancelAction)
                Button("Копировать…") { chooseDestination() }.disabled(selected.isEmpty || copying)
            }
        }
        .padding(20)
        .frame(width: 740, height: 480)
        .onAppear { catalog.show() }
        .onDisappear { catalog.hide() }
        .onChange(of: catalog.current) { selection = [] }
        .onChange(of: catalog.restricted) { if catalog.restricted { selection = [] } }
        .task(id: preview?.id) { await loadThumbnail(preview) }
        .alert("Не удалось скопировать", isPresented: Binding(
            get: { catalog.copyFailure != nil }, set: { if !$0 { catalog.copyFailure = nil } }
        )) { Button("Закрыть") {} } message: { Text(catalog.copyFailure ?? "") }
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
            HStack {
                Table(catalog.files, selection: $selection) {
                    TableColumn("Имя", value: \.name)
                    TableColumn("Дата") { item in
                        if let date = item.file.creationDate { Text(date, format: .dateTime.day().month().year()) }
                    }.width(95)
                    TableColumn("Размер") { item in
                        Text(ByteCountFormatter.string(fromByteCount: item.file.fileSize, countStyle: .file))
                    }.width(85)
                }
                Group {
                    if let thumbnail, preview != nil {
                        Image(nsImage: thumbnail).resizable().scaledToFit()
                    } else {
                        Text(preview == nil ? "Выберите один файл для предпросмотра" : previewMessage)
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }.frame(width: 190)
            }.disabled(copying)
        }
    }

    private func loadThumbnail(_ item: DeviceFile?) async {
        thumbnail = nil
        previewMessage = "Загрузка миниатюры…"
        guard let item else { return }
        let data: Data? = await withCheckedContinuation { continuation in
            item.file.requestThumbnailData(options: nil) { data, _ in continuation.resume(returning: data) }
        }
        guard !Task.isCancelled else { return }
        thumbnail = data.flatMap(NSImage.init(data:))
        if thumbnail == nil { previewMessage = "Миниатюра недоступна. Скопируйте файл, чтобы открыть его." }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "Куда скопировать фото и видео?"
        panel.prompt = "Копировать сюда"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        guard panel.runModal() == .OK else { return }
        guard let directory = panel.url else {
            catalog.copyFailure = "Не удалось определить выбранную папку."
            return
        }

        let items = selected
        guard !items.isEmpty else {
            catalog.copyFailure = "Выбранные файлы больше недоступны."
            return
        }
        Task {
            do {
                try await catalog.copy(items, to: directory)
                selection = []
            } catch {
                catalog.copyFailure = error.localizedDescription
            }
        }
    }
}
