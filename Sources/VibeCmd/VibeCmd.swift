import SwiftUI
import AudioToolbox
import Carbon.HIToolbox
import OSLog
import QuickLook
import Quartz
import Files

@main
struct VibeCmd: App {
    @State private var deviceCatalog = DeviceCatalog()

    var body: some Scene {
        Window("VibeCmd", id: "main") {
            Commander(deviceCatalog: deviceCatalog)
                .frame(minWidth: 860, minHeight: 470)
        }
        .defaultSize(width: 1150, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {}
            HelpCommands()
            CommandGroup(after: .appSettings) {
                Button("Доступ к файлам и папкам…") {
                    let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
                    if !NSWorkspace.shared.open(settings) {
                        let alert = NSAlert()
                        alert.messageText = "Откройте Системные настройки → Конфиденциальность и безопасность → Файлы и папки."
                        alert.runModal()
                    }
                }
            }
        }

        WindowGroup("Свойства", id: "properties", for: Entry.self) { $entry in
            if let entry { Properties(entry: entry) }
        }
        .windowResizability(.contentSize)

        Settings { Preferences() }

        Window("Справка VibeCmd", id: "help") { HelpView() }
            .defaultSize(width: 560, height: 580)
    }
}

enum Command: String, CaseIterable, Identifiable {
    case rename = "Переименовать", preview = "Просмотр", edit = "Редактор"
    case copy = "Копировать", move = "Переместить", create = "Новая папка", trash = "В Корзину"
    case server = "Подключиться к серверу", path = "Перейти к папке"
    case archive = "Сжать…"
    case extract = "Распаковать…"
    case createText = "Новый текстовый документ"
    var id: Self { self }
    var icon: String {
        switch self {
        case .rename: "pencil"
        case .preview: "eye"
        case .edit: "square.and.pencil"
        case .copy: "doc.on.doc"
        case .move: "arrow.right.square"
        case .create: "folder.badge.plus"
        case .createText: "doc.badge.plus"
        case .trash: "trash"
        case .server: "network"
        case .path: "folder"
        case .archive: "archivebox"
        case .extract: "shippingbox"
        }
    }
}

@MainActor
struct Commander: View {
    let deviceCatalog: DeviceCatalog
    @State private var left = Pane("left", grid: false)
    @State private var right = Pane("right", grid: true)
    @State private var rightActive = false
    @State private var deviceSide: Bool?
    @State private var deviceSelection: Set<ObjectIdentifier> = []
    @State private var prompt: Command?
    @State private var input = ""
    @State private var preview: URL?
    @State private var previewSource: (pane: Pane, items: [URL])?
    @State private var previewKeyMonitor: Any?
    @Environment(\.openWindow) private var openWindow
    @State private var failure: String?
    @State private var busy = false
    @State private var copyStatus: (names: [String], destination: URL, progress: FileCopyProgress, fromDevice: Bool)?
    @State private var copyControl: CopyControl?
    @State private var copyTask: Task<Void, Never>?
    @State private var copyPaused = false
    @State private var copyCancelling = false
    @FocusState private var focus: Bool?

    private var active: Pane { rightActive ? right : left }
    private var other: Pane { rightActive ? left : right }
    private var deviceActive: Bool { deviceSide == rightActive }
    private var selectedDeviceFiles: [DeviceFile] {
        deviceCatalog.files.filter { deviceSelection.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                pane(left, rightSide: false)
                pane(right, rightSide: true)
            }
            Divider()
            HStack(spacing: 0) {
                ForEach(Array(Command.allCases.prefix(7).enumerated()), id: \.offset) { index, action in
                    Button { perform(action) } label: {
                        VStack(spacing: 4) {
                            Label(action.rawValue, systemImage: action.icon)
                                .foregroundStyle(action == .trash ? Color.red : .primary)
                            Text("F\(index + 2)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(0xf705 + index)!)), modifiers: [])
                    .disabled(!available(action))
                    if index < 6 { Divider().frame(height: 28) }
                }
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Обновить", systemImage: "arrow.clockwise") { refresh() }.keyboardShortcut("r")
                Button(Command.create.rawValue, systemImage: Command.create.icon) { perform(.create) }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!available(.create))
                Button("Свойства", systemImage: "info.circle") {
                    if let entry = active.selected.first { openWindow(id: "properties", value: entry) }
                }
                    .keyboardShortcut("i").disabled(deviceSide == rightActive || active.readOnly || active.selection.count != 1)
                Button(Command.archive.rawValue, systemImage: Command.archive.icon) { perform(.archive) }
                    .keyboardShortcut("k", modifiers: [.command, .shift]).disabled(!available(.archive))
                Button("Перейти к папке", systemImage: "folder") { perform(.path) }
                    .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!available(.path))
                Button("Подключиться к SMB", systemImage: "network") { perform(.server) }.keyboardShortcut("k")
                Toggle(isOn: Binding(get: { active.hidden }, set: { active.hidden = $0; active.load() })) {
                    Label("Скрытые файлы", systemImage: "eye.slash")
                }.keyboardShortcut(".", modifiers: [.command, .shift]).disabled(deviceSide == rightActive)
            }
        }
        .disabled(busy)
        .overlay {
            if let status = copyStatus {
                CopyProgressView(names: status.names, destination: status.destination, progress: status.progress,
                                 fromDevice: status.fromDevice, paused: copyPaused, cancelling: copyCancelling,
                                 togglePause: {
                                     copyPaused.toggle()
                                     copyControl?.setPaused(copyPaused)
                                 }, cancel: {
                                     copyCancelling = true
                                     copyControl?.cancel()
                                     copyTask?.cancel()
                                 })
            }
            else if busy { ProgressView("Выполняется операция…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) }
        }
        .onExitCommand { if deviceActive { deviceSelection.removeAll() } }
        .quickLookPreview($preview, in: previewSource?.items ?? [])
        .onChange(of: preview) { _, id in
            if let id {
                previewSource?.pane.select(id)
                if previewKeyMonitor == nil {
                    previewKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        guard let panel = event.window as? QLPreviewPanel, let source = previewSource,
                              let direction = Self.quickLookRowDirection(event)
                        else { return event }
                        if let index = Self.quickLookRowIndex(from: panel.currentPreviewItemIndex, direction: direction,
                                                             columns: source.pane.grid ? source.pane.gridColumns : 1,
                                                             count: source.items.count) {
                            panel.currentPreviewItemIndex = index
                            preview = source.items[index]
                        }
                        return nil
                    }
                }
            } else {
                previewSource = nil
                stopMonitoringPreviewKeys()
            }
        }
        .sheet(item: $prompt, onDismiss: { activate(rightActive) }) { action in
            if action == .extract, let source = active.selectedArchive {
                ExtractionDialog(source: source) { target, password in
                    prompt = nil
                    execute { try ArchiveExtraction.extract(source, to: target, password: password) }
                }
            } else if action == .archive {
                ArchiveDialog(sources: active.selected.map(\.id), directory: active.location) { job in
                    prompt = nil
                    execute { try job.run() }
                }
            } else {
                dialog(action)
            }
        }
        .alert("Не удалось выполнить операцию", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("Закрыть") {} } message: { Text(failure ?? "") }
        .onAppear {
            refresh()
            focus = deviceSide == rightActive ? nil : rightActive
            if deviceSide != nil { deviceCatalog.show() }
        }
        .onDisappear {
            if deviceSide != nil { deviceCatalog.hide() }
            stopMonitoringPreviewKeys()
        }
        .onChange(of: deviceCatalog.copyDestination) { previous, current in
            guard let previous, current == nil else { return }
            for pane in [left, right] where !pane.readOnly && pane.location.standardizedFileURL.path == previous.standardizedFileURL.path {
                pane.load()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !busy && prompt == nil { refresh() }
        }
    }

    private func stopMonitoringPreviewKeys() {
        if let previewKeyMonitor {
            NSEvent.removeMonitor(previewKeyMonitor)
            self.previewKeyMonitor = nil
        }
    }

    static func quickLookRowDirection(_ event: NSEvent) -> Int? {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return nil }
        return switch Int(event.keyCode) {
        case kVK_UpArrow: -1
        case kVK_DownArrow: 1
        default: nil
        }
    }

    static func quickLookRowIndex(from index: Int, direction: Int, columns: Int, count: Int) -> Int? {
        let indices = 0..<count
        guard indices.contains(index) else { return nil }
        let next = index + direction * columns
        return indices.contains(next) ? next : nil
    }

    private func pane(_ model: Pane, rightSide: Bool) -> some View {
        let media = deviceSide == rightSide
            ? DeviceMediaView(catalog: deviceCatalog, selection: $deviceSelection, activate: { activate(rightSide) })
            : nil
        return Browser(model: model, active: rightActive == rightSide, focus: $focus, side: rightSide,
                previewedItem: previewSource?.pane === model ? preview : nil,
                activate: { activate(rightSide) },
                swap: { activate(!rightSide) },
                open: { entry in
                    if entry.folder { model.load(entry.id) }
                    else if model.readOnly { model.error = "В архиве доступен только просмотр списка файлов." }
                    else if ArchiveFormat(rawValue: entry.id.pathExtension.lowercased()) != nil {
                        model.load(entry.id, archive: entry.id)
                    }
                    else if !NSWorkspace.shared.open(entry.id) { failure = "Не удалось открыть \(entry.name)" }
                }, properties: { openWindow(id: "properties", value: $0) }, perform: perform,
                trashImmediately: {
                    guard prompt == nil, !busy, available(.trash) else { return }
                    submit(.trash)
                },
                showDeviceMedia: {
                    let wasHidden = deviceSide == nil
                    if deviceSide != rightSide { deviceSelection.removeAll() }
                    deviceSide = rightSide
                    activate(rightSide)
                    if wasHidden { deviceCatalog.show() }
                }, deviceMedia: media, hideDeviceMedia: {
                    guard deviceSide == rightSide else { return }
                    deviceSide = nil
                    deviceSelection.removeAll()
                    deviceCatalog.hide()
                    activate(rightSide)
                })
            .frame(minWidth: 415, maxWidth: .infinity)
    }

    private func activate(_ rightSide: Bool) {
        rightActive = rightSide
        // The native device table takes focus on mouse-down; clearing it here can consume the first click.
        if deviceSide != rightSide { focus = rightSide }
    }

    private func refresh() { left.load(); right.load() }

    private func available(_ action: Command) -> Bool {
        if deviceActive {
            return action == .server ||
                (action == .copy && deviceCatalog.copyDestination == nil && !selectedDeviceFiles.isEmpty)
        }
        if active.readOnly && action != .path && action != .server { return false }
        return switch action {
        case .rename, .preview: active.selection.count == 1
        case .edit: active.selection.count == 1 && active.selected.first?.folder == false
        case .copy: !active.selected.isEmpty
        case .move: deviceSide == nil && !other.readOnly && !active.selection.isEmpty && active.location != other.location
        case .trash, .archive: !active.selection.isEmpty
        case .extract: active.selectedArchive != nil
        default: true
        }
    }

    private func perform(_ action: Command) {
        guard !busy, available(action) else { NSSound.beep(); return }
        switch action {
        case .copy: copy(); return
        case .preview:
            if let url = active.selectedArchive {
                active.load(url, archive: url)
            } else if let item = active.selected.first {
                let visible = active.visible.map(\.id)
                previewSource = (active, visible.contains(item.id) ? visible : [item.id])
                preview = item.id
            }
            return
        case .edit:
            guard let file = active.selection.first,
                  let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
            else { failure = "TextEdit не найден"; return }
            Task {
                do { _ = try await NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: .init()) }
                catch { failure = error.localizedDescription }
            }
            return
        case .rename: input = active.selected.first?.name ?? ""
        case .create: input = "Новая папка"
        case .createText: input = "\(action.rawValue).txt"
        case .server: input = "smb://"
        case .path: input = active.location.path
        default: input = ""
        }
        prompt = action
    }

    private func copy() {
        let fromDevice = deviceActive
        let items = fromDevice ? selectedDeviceFiles : []
        let entries = fromDevice ? [] : active.selected
        let names = fromDevice ? items.map(\.name) : entries.map(\.name)
        let otherIsFolder = (fromDevice || deviceSide == nil) && !other.readOnly
        let panel = NSOpenPanel()
        panel.title = "Куда скопировать файлы?"
        if names.count == 1, let name = names.first {
            panel.message = "Будет скопировано: \(name)"
        } else {
            panel.message = "Выбрано объектов: \(names.count)"
            let summary = NSHostingView(rootView: ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(names.indices, id: \.self) { index in
                        Text(verbatim: names[index])
                            .lineLimit(1).truncationMode(.middle)
                            .help(names[index])
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            })
            summary.frame.size = NSSize(width: 400, height: CGFloat(min(names.count, 5)) * 22 + 12)
            panel.accessoryView = summary
            panel.isAccessoryViewDisclosed = true
        }
        panel.prompt = "Копировать сюда"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = otherIsFolder ? other.location : (fromDevice ? nil : active.location)
        guard panel.runModal() == .OK else { return }
        guard let directory = panel.url else {
            failure = "Не удалось определить выбранную папку."
            return
        }
        guard !fromDevice || Set(items.map(\.id)).isSubset(of: Set(deviceCatalog.files.map(\.id))) else {
            failure = "Выбранные файлы больше недоступны."
            return
        }
        func report(_ progress: FileCopyProgress) {
            copyStatus = (names, directory, progress, fromDevice)
        }
        let control = CopyControl()
        copyControl = control
        busy = true
        report(FileCopyProgress(index: 0, fraction: nil))
        copyTask = Task {
            defer {
                copyStatus = nil
                copyControl = nil
                copyTask = nil
                copyPaused = false
                copyCancelling = false
                busy = false
                if !fromDevice { refresh() }
            }
            do {
                if fromDevice {
                    let result = try await deviceCatalog.copy(items, to: directory, control: control, progress: report)
                    deviceSelection.subtract(result.copied)
                    if !result.failures.isEmpty {
                        let shown = result.failures.prefix(5).joined(separator: "\n")
                        let remaining = result.failures.count - min(5, result.failures.count)
                        let more = remaining > 0 ? "\nЕщё не скопировано: \(remaining)." : ""
                        let skipped = items.count - result.copied.count - result.failures.count
                        let stopped = skipped > 0 ? "\nНе обработано после остановки: \(skipped)." : ""
                        failure = "Скопировано: \(result.copied.count) из \(items.count).\n\n\(shown)\(more)\(stopped)"
                    }
                } else {
                    let urls = entries.map(\.id)
                    let (updates, continuation) = AsyncStream<FileCopyProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
                    let worker = Task.detached(priority: .userInitiated) {
                        defer { continuation.finish() }
                        try FileAction.copy(directory).run(urls, copyControl: control) { continuation.yield($0) }
                    }
                    for await update in updates { report(update) }
                    try await worker.value
                }
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func dialog(_ action: Command) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(action.rawValue, systemImage: action.icon).font(.title2.bold())
            if [.move, .trash].contains(action) {
                Text(active.selection.count == 1 ? active.selected.first?.name ?? "" : "Выбрано объектов: \(active.selection.count)")
                if action != .trash {
                    Text("Куда: \(other.location.path)").foregroundStyle(.secondary)
                }
            } else {
                TextField(action == .server ? "smb://server/share" : action.rawValue, text: $input)
                if action == .server { Text("smb://сервер/ресурс · Вход через macOS").foregroundStyle(.secondary) }
            }
            HStack {
                Spacer()
                Button("Отмена") { prompt = nil }.keyboardShortcut(.cancelAction)
                Button(action.rawValue, role: action == .trash ? .destructive : nil) {
                    prompt = nil
                    submit(action)
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 440)
    }

    private func submit(_ command: Command) {
        let operation: FileAction
        switch command {
        case .create: operation = .create(active.location, input)
        case .createText: operation = .createText(active.location, input)
        case .rename: operation = .rename(input)
        case .move: operation = .move(other.location)
        case .trash: operation = .trash
        case .path:
            let path = (input as NSString).expandingTildeInPath
            active.load(URL(fileURLWithPath: path, isDirectory: true, relativeTo: active.location).standardizedFileURL)
            return
        case .server:
            guard let url = URL(string: input), url.scheme?.lowercased() == "smb",
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  NSWorkspace.shared.open(url) else {
                failure = "Укажите адрес smb://сервер/ресурс без логина и пароля."
                return
            }
            return
        case .copy, .preview, .edit, .archive, .extract: return
        }
        let urls = active.selected.map(\.id)
        execute(onSuccess: {
            if command == .trash && !urls.isEmpty { Self.playTrashSound() }
        }) {
            try operation.run(urls)
        }
    }

    private static func playTrashSound() {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif"
        let logger = Logger(subsystem: "local.vibecmd.app", category: "SystemSound")
        var sound: SystemSoundID = 0
        let status = AudioServicesCreateSystemSoundID(URL(fileURLWithPath: path) as CFURL, &sound)
        guard status == kAudioServicesNoError else {
            logger.error("Could not load Finder Trash sound: \(status)")
            return
        }
        AudioServicesPlaySystemSoundWithCompletion(sound) { [sound] in
            let status = AudioServicesDisposeSystemSoundID(sound)
            if status != kAudioServicesNoError { logger.error("Could not dispose of Trash sound: \(status)") }
        }
    }

    private func execute(onSuccess: (@MainActor () -> Void)? = nil, _ work: @escaping @Sendable () throws -> Void) {
        busy = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated, operation: work).value
                onSuccess?()
            } catch { failure = error.localizedDescription }
            busy = false
            refresh()
        }
    }
}
