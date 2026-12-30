import SwiftUI
import QuickLook
import Files

@main
struct VibeCmd: App {
    @State private var deviceCatalog = DeviceCatalog()
    @State private var deviceDestination: URL?

    var body: some Scene {
        Window("VibeCmd", id: "main") {
            Commander(deviceCatalog: deviceCatalog, deviceDestination: $deviceDestination)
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

        Window("Фото и видео с устройства", id: "device-media") {
            DeviceMediaView(destination: deviceDestination, catalog: deviceCatalog)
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
    var id: Self { self }
    var icon: String {
        switch self {
        case .rename: "pencil"
        case .preview: "eye"
        case .edit: "square.and.pencil"
        case .copy: "doc.on.doc"
        case .move: "arrow.right.square"
        case .create: "folder.badge.plus"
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
    @Binding var deviceDestination: URL?
    @State private var left = Pane("left", grid: false)
    @State private var right = Pane("right", grid: true)
    @State private var rightActive = false
    @State private var prompt: Command?
    @State private var input = ""
    @State private var preview: URL?
    @Environment(\.openWindow) private var openWindow
    @State private var failure: String?
    @State private var busy = false
    @FocusState private var focus: Bool?

    private var active: Pane { rightActive ? right : left }
    private var other: Pane { rightActive ? left : right }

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
                Button("Свойства", systemImage: "info.circle") {
                    if let entry = active.selected.first { openWindow(id: "properties", value: entry) }
                }
                    .keyboardShortcut("i").disabled(active.readOnly || active.selection.count != 1)
                Button(Command.archive.rawValue, systemImage: Command.archive.icon) { perform(.archive) }
                    .keyboardShortcut("k", modifiers: [.command, .shift]).disabled(!available(.archive))
                Button("Перейти к папке", systemImage: "folder") { perform(.path) }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Подключиться к SMB", systemImage: "network") { perform(.server) }.keyboardShortcut("k")
                Toggle(isOn: Binding(get: { active.hidden }, set: { active.hidden = $0; active.load() })) {
                    Label("Скрытые файлы", systemImage: "eye.slash")
                }.keyboardShortcut(".", modifiers: [.command, .shift])
            }
        }
        .disabled(busy)
        .overlay { if busy { ProgressView("Выполняется операция…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .quickLookPreview($preview)
        .sheet(item: $prompt, onDismiss: { focus = rightActive }) { action in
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
        .onAppear { refresh(); focus = false }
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

    private func pane(_ model: Pane, rightSide: Bool) -> some View {
        Browser(model: model, active: rightActive == rightSide, focus: $focus, side: rightSide,
                activate: { rightActive = rightSide; focus = rightSide },
                swap: { rightActive.toggle(); focus = rightActive },
                open: { entry in
                    if entry.folder { model.load(entry.id) }
                    else if model.readOnly { model.error = "В архиве доступен только просмотр списка файлов." }
                    else if ArchiveFormat(rawValue: entry.id.pathExtension.lowercased()) != nil {
                        model.load(entry.id, archive: entry.id)
                    }
                    else if !NSWorkspace.shared.open(entry.id) { failure = "Не удалось открыть \(entry.name)" }
                }, properties: { openWindow(id: "properties", value: $0) }, perform: perform,
                showDeviceMedia: {
                    rightActive = rightSide
                    deviceDestination = other.readOnly ? nil : other.location
                    openWindow(id: "device-media")
                })
            .frame(minWidth: 415, maxWidth: .infinity)
    }

    private func refresh() { left.load(); right.load() }

    private func available(_ action: Command) -> Bool {
        if active.readOnly && action != .path && action != .server { return false }
        return switch action {
        case .rename, .preview: active.selection.count == 1
        case .edit: active.selection.count == 1 && active.selected.first?.folder == false
        case .copy, .move: !other.readOnly && !active.selection.isEmpty && active.location != other.location
        case .trash, .archive: !active.selection.isEmpty
        case .extract: active.selectedArchive != nil
        default: true
        }
    }

    private func perform(_ action: Command) {
        guard !busy, available(action) else { NSSound.beep(); return }
        switch action {
        case .preview:
            if let url = active.selectedArchive {
                active.load(url, archive: url)
            } else {
                preview = active.selection.first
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
        case .server: input = "smb://"
        case .path: input = active.location.path
        default: input = ""
        }
        prompt = action
    }

    private func dialog(_ action: Command) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(action.rawValue, systemImage: action.icon).font(.title2.bold())
            if [.copy, .move, .trash].contains(action) {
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
        case .rename: operation = .rename(input)
        case .copy: operation = .copy(other.location)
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
        case .preview, .edit, .archive, .extract: return
        }
        let urls = active.selected.map(\.id)
        execute { try operation.run(urls) }
    }

    private func execute(_ work: @escaping @Sendable () throws -> Void) {
        busy = true
        Task {
            do { try await Task.detached(priority: .userInitiated, operation: work).value }
            catch { failure = error.localizedDescription }
            busy = false
            refresh()
        }
    }
}
