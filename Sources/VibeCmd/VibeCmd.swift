import SwiftUI
import AudioToolbox
import Carbon.HIToolbox
import OSLog
import QuickLook
import Quartz
import Files

private struct FileUndoCommand {
    let title: String
    let perform: () -> Void
}

private extension FocusedValues {
    @Entry var fileUndo: FileUndoCommand?
    @Entry var fileRedo: FileUndoCommand?
}

private struct FileUndoCommands: Commands {
    @FocusedValue(\.fileUndo) private var undo
    @FocusedValue(\.fileRedo) private var redo

    var body: some Commands {
        CommandGroup(after: .undoRedo) {
            Button(undo?.title ?? "Отменить файловую операцию") { undo?.perform() }.disabled(undo == nil)
            Button(redo?.title ?? "Повторить файловую операцию") { redo?.perform() }.disabled(redo == nil)
        }
    }
}

private struct FileUndoShortcut: NSViewRepresentable {
    let perform: (_ redo: Bool) -> Bool

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.perform = perform }

    final class Monitor: NSView {
        var perform: ((Bool) -> Bool)?
        private var token: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token { NSEvent.removeMonitor(token) }
            token = nil
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                      !(window.firstResponder is NSTextView),
                      modifiers == .command || modifiers == [.command, .shift],
                      event.characters?.lowercased() == "z" || event.charactersIgnoringModifiers?.lowercased() == "z"
                else { return event }
                if event.isARepeat { return nil }
                return self.perform?(modifiers.contains(.shift)) == true ? nil : event
            }
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: OpenWindowAction?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let openMainWindow else { return true }
        openMainWindow(id: "main")
        return false
    }
}

@main
struct VibeCmd: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var deviceCatalog = DeviceCatalog()

    var body: some Scene {
        Window("VibeCmd", id: "main") {
            Commander(deviceCatalog: deviceCatalog, registerWindowOpener: { appDelegate.openMainWindow = $0 })
                .frame(minWidth: 860, minHeight: 470)
        }
        .defaultSize(width: 1150, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {}
            FileUndoCommands()
            HelpCommands()
            ThumbnailCommands()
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
    case batchRename = "Пакетное переименование…"
    case archivePreview = "Просмотр файла из архива"
    case folderSearch = "Поиск по подпапкам…"
    var id: Self { self }
    var icon: String {
        switch self {
        case .rename, .batchRename: "pencil"
        case .preview, .archivePreview: "eye"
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
        case .folderSearch: "magnifyingglass"
        }
    }
}

@MainActor
struct Commander: View {
    let deviceCatalog: DeviceCatalog
    let registerWindowOpener: (OpenWindowAction) -> Void
    @State private var left = Pane("left", grid: false)
    @State private var right = Pane("right", grid: true)
    @State private var favorites = FavoriteFolders()
    @AppStorage("rightPaneActive") private var rightActive = false
    @AppStorage("singlePane") private var singlePane = false
    @State private var splitRatio: CGFloat = 0.5
    @State private var deviceSide: Bool?
    @State private var deviceSelection: Set<ObjectIdentifier> = []
    @State private var prompt: Command?
    @State private var pendingCopy: (urls: [URL], items: [DeviceFile], names: [String], directory: URL, archive: ArchiveSelection?)?
    @State private var retryingArchive: UUID?
    @State private var searchCopy: (urls: [URL], directory: URL)?
    @State private var input = ""
    @State private var preview: URL?
    @State private var previewSource: (pane: Pane, items: [URL])?
    @State private var archivePreview: ArchiveSelection.Materialized?
    @State private var pendingPreview: ArchiveSelection?
    @State private var previewKeyMonitor: Any?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var failure: String?
    @State private var failedRedo: Bool?
    @State private var busy = false
    @State private var transfers = TransferQueue<TransferRequest>()
    @State private var transferProgress = FileCopyProgress(index: 0, fraction: nil)
    @State private var transferBackground = false
    @State private var showTransfers = false
    @State private var copyControl: CopyControl?
    @State private var copyTask: Task<Void, Never>?
    @State private var copyPaused = false
    @State private var copyCancelling = false
    @State private var fileClipboard = FileClipboard()
    private typealias HistoryBatch = (operation: String, steps: [FileUndoStep])
    @State private var undoHistory: [HistoryBatch] = []
    @State private var redoHistory: [HistoryBatch] = []
    @FocusState private var focus: Bool?

    private var active: Pane { rightActive ? right : left }
    private var other: Pane { rightActive ? left : right }
    private var deviceActive: Bool { deviceSide == rightActive }
    private var transferring: Bool { transfers.active != nil }
    private var selectedDeviceFiles: [DeviceFile] {
        deviceCatalog.files.filter { deviceSelection.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            panes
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
        .background(FileUndoShortcut { redo in
            guard let command = historyCommand(redo: redo) else { return false }
            command.perform()
            return true
        })
        .focusedSceneValue(\.fileUndo, historyCommand(redo: false))
        .focusedSceneValue(\.fileRedo, historyCommand(redo: true))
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
                Button(Command.batchRename.rawValue, systemImage: "character.cursor.ibeam") { perform(.batchRename) }
                    .keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!available(.batchRename))
                Button(Command.folderSearch.rawValue, systemImage: Command.folderSearch.icon) { perform(.folderSearch) }
                    .keyboardShortcut("f").disabled(!available(.folderSearch))
                transferQueueButton
                Button("Перейти к папке", systemImage: "folder") { perform(.path) }
                    .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!available(.path))
                Button("Подключиться к SMB", systemImage: "network") { perform(.server) }.keyboardShortcut("k")
                Toggle(isOn: Binding(get: { active.hidden }, set: { active.hidden = $0; active.load() })) {
                    Label("Скрытые файлы", systemImage: "eye.slash")
                }.keyboardShortcut(".", modifiers: [.command, .shift]).disabled(deviceSide == rightActive)
                Button(singlePane ? "Показать две панели" : "Показать одну панель",
                       systemImage: singlePane ? "rectangle.split.2x1" : "rectangle") {
                    if singlePane { splitRatio = 0.5 }
                    singlePane.toggle()
                    activate(rightActive)
                }
                .help(singlePane ? "Показать две панели" : "Показать одну панель")
            }
        }
        .disabled(busy || (transferring && !transferBackground))
        .overlay {
            if let current = transfers.active, !transferBackground {
                transferView(current.request, background: { transferBackground = true })
            }
            else if busy { ProgressView("Выполняется операция…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) }
        }
        .onExitCommand { if deviceActive { deviceSelection.removeAll() } }
        .quickLookPreview($preview, in: previewSource?.items ?? preview.map { [$0] } ?? [])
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
                archivePreview = nil
                stopMonitoringPreviewKeys()
            }
        }
        .sheet(item: $prompt, onDismiss: {
            pendingCopy = nil
            pendingPreview = nil
            retryingArchive = nil
            input = ""
            activate(rightActive)
            if let request = searchCopy {
                searchCopy = nil
                Task { @MainActor in
                    pendingCopy = (request.urls, [], request.urls.map(\.lastPathComponent), request.directory, nil)
                    prompt = .copy
                }
            } else {
                runNextTransfer()
            }
        }) { action in
            if action == .copy, let request = pendingCopy {
                CopyDialog(names: request.names, directory: request.directory, fromArchive: request.archive != nil) { directory, password, background in
                    prompt = nil
                    if let retryingArchive { transfers.removeResult(retryingArchive) }
                    let source: TransferRequest.Source
                    if let archive = request.archive { source = .archive(archive, password: password) }
                    else if request.items.isEmpty { source = .local(request.urls) }
                    else { source = .device(request.items) }
                    enqueue(source, to: directory, background: background || retryingArchive != nil)
                }
            } else if action == .extract, let source = active.selectedArchive {
                ExtractionDialog(source: source) { target, password in
                    prompt = nil
                    execute { try ArchiveExtraction.extract(source, to: target, password: password) }
                }
            } else if action == .archive {
                ArchiveDialog(sources: active.selected.map(\.id), directory: active.location) { job in
                    prompt = nil
                    execute { try job.run() }
                }
            } else if action == .batchRename {
                BatchRenameDialog(entries: active.selected) { changes in
                    prompt = nil
                    let undo = FileUndoLog()
                    execute(onCompletion: { recordUndo("переименование", undo) }) {
                        try BatchRename.run(changes, undo: undo)
                    }
                }
            } else if action == .archivePreview, let selection = pendingPreview {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Пароль архива").font(.title2.bold())
                    SecureField("Пароль", text: $input)
                    HStack {
                        Spacer()
                        Button("Отмена") { prompt = nil }.keyboardShortcut(.cancelAction)
                        Button("Открыть") {
                            let password = input
                            input = ""
                            prompt = nil
                            openArchivePreview(selection, password: password)
                        }.keyboardShortcut(.defaultAction).disabled(input.isEmpty)
                    }
                }.padding(24).frame(width: 380)
            } else if action == .folderSearch {
                let pane = active
                FolderSearchDialog(root: pane.location, hidden: pane.hidden, reveal: { entry in
                    prompt = nil
                    pane.load(entry.id.deletingLastPathComponent(), revealing: entry.id)
                }, copy: { entries in
                    let otherIsFolder = !singlePane && deviceSide == nil && !other.readOnly
                    searchCopy = (entries.map(\.id), otherIsFolder ? other.location : pane.location)
                    prompt = nil
                })
            } else {
                dialog(action)
            }
        }
        .alert("Не удалось выполнить операцию", isPresented: failurePresented) {
            failureButtons
        } message: { Text(failure ?? "") }
        .onAppear {
            registerWindowOpener(openWindow)
            left.restore()
            right.restore()
            focus = deviceSide == rightActive ? nil : rightActive
            if deviceSide != nil { deviceCatalog.show() }
        }
        .onDisappear {
            if deviceSide != nil { deviceCatalog.hide() }
            stopMonitoringPreviewKeys()
        }
        .task(id: fileClipboard.cutChangeCount) { @MainActor in
            guard let count = fileClipboard.cutChangeCount else { return }
            while NSPasteboard.general.changeCount == count {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            fileClipboard.discardStaleCut()
        }
        .onChange(of: deviceCatalog.copyDestination) { previous, current in
            guard let previous, current == nil else { return }
            for pane in [left, right] where !pane.readOnly && pane.location.standardizedFileURL.path == previous.standardizedFileURL.path {
                pane.load()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fileClipboard.discardStaleCut()
            if !busy && prompt == nil {
                left.refreshIfIdle()
                right.refreshIfIdle()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            guard let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            left.volumeDidUnmount(volume)
            right.volumeDidUnmount(volume)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { notification in
            guard let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            left.volumeDidMount(volume)
            right.volumeDidMount(volume)
        }
    }

    private var failurePresented: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil; failedRedo = nil } })
    }

    @ViewBuilder private var failureButtons: some View {
        Button("Закрыть", role: .cancel) {}
        if let redo = failedRedo {
            Button("Забыть эту операцию", role: .destructive) {
                if redo { _ = redoHistory.popLast() }
                else { _ = undoHistory.popLast() }
            }
        }
    }

    private var panes: some View {
        GeometryReader { geometry in
            let dividerWidth: CGFloat = 7
            let available = max(0, geometry.size.width - dividerWidth)
            let leftWidth = Self.splitWidth(available * splitRatio, available: available)
            HStack(spacing: 0) {
                if !singlePane || !rightActive {
                    pane(left, rightSide: false, width: singlePane ? geometry.size.width : leftWidth)
                }
                if !singlePane {
                    Color(nsColor: .windowBackgroundColor)
                        .overlay { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }
                        .frame(width: dividerWidth)
                        .contentShape(Rectangle())
                        .onHover { ($0 ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("panes")).onChanged { drag in
                            guard available > 0 else { return }
                            splitRatio = Self.splitWidth(drag.location.x - dividerWidth / 2, available: available) / available
                        })
                        .accessibilityLabel("Разделитель панелей")
                        .accessibilityAdjustableAction { direction in
                            guard available > 0 else { return }
                            switch direction {
                            case .increment: splitRatio = Self.splitWidth(leftWidth + 20, available: available) / available
                            case .decrement: splitRatio = Self.splitWidth(leftWidth - 20, available: available) / available
                            @unknown default: break
                            }
                        }
                }
                if !singlePane || rightActive {
                    pane(right, rightSide: true, width: singlePane ? geometry.size.width : available - leftWidth)
                }
            }
            .coordinateSpace(name: "panes")
            .background {
                if !singlePane {
                    PaneActivation(leftWidth: leftWidth, dividerWidth: dividerWidth) { rightSide in
                        if rightActive != rightSide { activate(rightSide) }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
        }
    }

    private static let minimumPaneWidth: CGFloat = 415

    private static func splitWidth(_ suggested: CGFloat, available: CGFloat) -> CGFloat {
        let minimum = min(minimumPaneWidth, available / 2)
        return min(max(suggested, minimum), available - minimum)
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

    private func pane(_ model: Pane, rightSide: Bool, width: CGFloat) -> some View {
        let media = deviceSide == rightSide
            ? DeviceMediaView(catalog: deviceCatalog, selection: $deviceSelection, activate: { activate(rightSide) })
            : nil
        return Browser(model: model, favorites: favorites, active: rightActive == rightSide, focus: $focus, side: rightSide,
                previewedItem: previewSource?.pane === model ? preview : nil,
                cutPaths: fileClipboard.cutPaths,
                activate: { activate(rightSide) },
                swap: singlePane ? nil : { activate(!rightSide) },
                open: { entry in
                    if model.readOnly && !entry.folder {
                        previewArchiveEntry(entry, in: model)
                        return
                    }
                    do {
                        if let directory = try entry.directoryForNavigation() { model.load(directory) }
                        else if ArchiveFormat(rawValue: entry.id.pathExtension.lowercased()) != nil {
                            model.load(entry.id, archive: entry.id)
                        } else if !NSWorkspace.shared.open(entry.id) {
                            failure = "Не удалось открыть \(entry.name)"
                        }
                    } catch {
                        failure = "Не удалось открыть \(entry.name): \(error.localizedDescription)"
                    }
                }, properties: { openWindow(id: "properties", value: $0) }, perform: perform,
                trashImmediately: {
                    guard prompt == nil, !busy, available(.trash) else { return }
                    submit(.trash)
                },
                clipboard: { handleClipboard($0, in: model) },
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
                }, inactiveTab: singlePane ? inactiveTab(oppositeOf: rightSide) : nil)
            .frame(minWidth: Self.minimumPaneWidth, maxWidth: .infinity)
            .frame(width: width)
    }

    private func inactiveTab(oppositeOf rightSide: Bool) -> Browser.InactiveTab {
        let otherSide = !rightSide
        let otherPane = otherSide ? right : left
        let showsDevice = deviceSide == otherSide
        return Browser.InactiveTab(side: otherSide,
                                   title: showsDevice ? "Фото и видео с USB-устройства" : otherPane.location.path,
                                   showsDevice: showsDevice,
                                   activate: { activate(otherSide, switchingTab: true) })
    }

    private func activate(_ rightSide: Bool, switchingTab: Bool = false) {
        guard switchingTab || !singlePane || rightActive == rightSide else { return }
        rightActive = rightSide
        // The native device table takes focus on mouse-down; clearing it here can consume the first click.
        if deviceSide != rightSide { focus = rightSide }
    }

    private func refresh() { left.load(); right.load() }

    private func available(_ action: Command) -> Bool {
        if transferring && ![.copy, .move, .preview, .path, .server, .folderSearch].contains(action) { return false }
        if deviceActive {
            return action == .server ||
                (action == .copy && !selectedDeviceFiles.isEmpty)
        }
        if active.readOnly && ![.path, .server, .copy, .preview].contains(action) { return false }
        return switch action {
        case .rename: !active.selected.isEmpty
        case .batchRename: active.selected.count > 1
        case .preview: active.selection.count == 1 && (!active.readOnly || active.selected.first?.folder == false)
        case .edit: active.selection.count == 1 && active.selected.first?.folder == false
        case .copy: !active.selected.isEmpty
        case .move: !singlePane && deviceSide == nil && !other.readOnly && !active.selection.isEmpty && active.location != other.location
        case .trash, .archive: !active.selection.isEmpty
        case .extract: active.selectedArchive != nil
        default: true
        }
    }

    private func perform(_ action: Command) {
        guard !busy, (!transferring || transferBackground), available(action) else { NSSound.beep(); return }
        switch action {
        case .copy: copy(); return
        case .preview:
            if active.readOnly, let item = active.selected.first {
                previewArchiveEntry(item, in: active)
            } else if let url = active.selectedArchive {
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
        case .rename:
            if active.selected.count > 1 { prompt = .batchRename; return }
            input = active.selected.first?.name ?? ""
        case .create: input = "Новая папка"
        case .createText: input = "\(action.rawValue).txt"
        case .server: input = "smb://"
        case .path: input = active.location.path
        default: input = ""
        }
        prompt = action
    }

    private func previewArchiveEntry(_ entry: Entry, in pane: Pane) {
        guard !busy, let archive = pane.archiveRoot, !entry.folder else { return }
        let selection = ArchiveSelection(archive: archive, entries: [entry])
        if pane.archiveNeedsPassword(for: entry) {
            pendingPreview = selection
            input = ""
            prompt = .archivePreview
        } else {
            openArchivePreview(selection, password: nil)
        }
    }

    private func openArchivePreview(_ selection: ArchiveSelection, password: String?) {
        busy = true
        Task {
            defer { busy = false; runNextTransfer() }
            do {
                let staged = try await Task.detached(priority: .userInitiated) {
                    try selection.materialize(in: FileManager.default.temporaryDirectory, password: password)
                }.value
                archivePreview = staged
                preview = staged.items.first
            } catch { failure = error.localizedDescription }
        }
    }

    private func copy() {
        let fromDevice = deviceActive
        let items = fromDevice ? selectedDeviceFiles : []
        let entries = fromDevice ? [] : active.selected
        let names = fromDevice ? items.map(\.name) : entries.map(\.name)
        let otherIsFolder = !singlePane && (fromDevice || deviceSide == nil) && !other.readOnly
        let directory = otherIsFolder ? other.location :
            (active.readOnly ? FileManager.default.homeDirectoryForCurrentUser : active.location)
        let archive = active.archiveRoot.map { ArchiveSelection(archive: $0, entries: entries) }
        pendingCopy = (entries.map(\.id), items, names, directory, fromDevice ? nil : archive)
        prompt = .copy
    }

    private func handleClipboard(_ action: FilePointer.ClipboardAction, in pane: Pane) {
        guard !busy, (!transferring || transferBackground), prompt == nil, !deviceActive,
              !pane.readOnly, !pane.loading else { NSSound.beep(); return }
        switch action {
        case .copy, .cut:
            let urls = pane.selected.map(\.id)
            guard !urls.isEmpty else { NSSound.beep(); return }
            do { try fileClipboard.write(urls, cut: action == .cut) }
            catch { failure = error.localizedDescription }
        case .paste:
            guard let contents = fileClipboard.read() else { NSSound.beep(); return }
            let directory = pane.location
            if contents.cut {
                guard !transferring else { NSSound.beep(); return }
                moveFromClipboard(contents, to: directory)
            } else {
                enqueue(.local(contents.urls), to: directory)
            }
        }
    }

    private func moveFromClipboard(_ contents: FileClipboard.Contents, to directory: URL) {
        let undo = FileUndoLog()
        busy = true
        Task {
            let (remaining, moveError) = await Task.detached { () -> ([URL], String?) in
                let move = FileAction.move(directory)
                for (index, url) in contents.urls.enumerated() {
                    do { try move.run([url], undo: undo) }
                    catch { return (Array(contents.urls[index...]), error.localizedDescription) }
                }
                return ([], nil)
            }.value
            recordUndo("перемещение", undo)
            failure = moveError
            do { try fileClipboard.finishMove(contents, remaining: remaining) }
            catch { failure = [moveError, error.localizedDescription].compactMap { $0 }.joined(separator: "\n") }
            busy = false
            refresh()
            runNextTransfer()
        }
    }

    private func enqueue(_ source: TransferRequest.Source, to directory: URL, background: Bool = false) {
        let job = TransferRequest(source: source, destination: directory, background: background || transferring)
        guard !job.names.isEmpty else { return }
        transfers.enqueue(job)
        runNextTransfer()
    }

    private func runNextTransfer() {
        guard !busy, prompt == nil, let job = transfers.startNext() else { return }
        let request = job.request
        let directory = request.destination
        let resolve: CopyConflict.Resolve = { target, canReplace in
            await resolveTransferConflict(target, canReplace: canReplace)
        }
        func report(_ progress: FileCopyProgress) { transferProgress = progress }
        let control = CopyControl()
        let undo = FileUndoLog()
        let ledger = TransferLedger()
        copyControl = control
        transferBackground = request.background
        report(FileCopyProgress(index: 0, fraction: nil))
        copyTask = Task {
            var errors: [String] = []
            var cancelled = false
            do {
                if case let .device(items) = request.source {
                    guard Set(items.map(\.id)).isSubset(of: Set(deviceCatalog.files.map(\.id))) else {
                        throw NSError(domain: "VibeCmd.Transfer", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "Выбранные файлы больше недоступны по USB."])
                    }
                    let result = try await deviceCatalog.copy(items, to: directory, control: control,
                                                              resolveConflict: resolve, undo: undo, progress: report)
                    deviceSelection.subtract(result.copied)
                    for index in result.processed {
                        ledger.record(index, copied: result.copied.contains(items[index].id))
                    }
                    errors = result.failures
                } else {
                    let (updates, continuation) = AsyncStream<FileCopyProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
                    let source = request.source
                    let worker = Task.detached(priority: .userInitiated) {
                        defer { continuation.finish() }
                        func done(_ index: Int, _ published: Bool) { ledger.record(index, copied: published) }
                        switch source {
                        case let .archive(archive, password):
                            try await archive.copy(to: directory, password: password, control: control,
                                                   resolve: resolve, undo: undo, itemDone: done,
                                                   itemFailed: { index, error in
                                ledger.recordFailure(index, "\(archive.entries[index].name): \(error.localizedDescription)")
                            }) { continuation.yield($0) }
                        case let .local(urls):
                            try await CopyConflict.copy(urls, to: directory, control: control, resolve: resolve, undo: undo,
                                                        itemDone: done, itemFailed: { index, error in
                                ledger.recordFailure(index, "\(urls[index].lastPathComponent): \(error.localizedDescription)")
                            }) {
                                continuation.yield($0)
                            }
                        case let .move(urls):
                            for (index, url) in urls.enumerated() {
                                try await control.waitUntilRunning()
                                continuation.yield(.init(index: index, fraction: nil))
                                do {
                                    try FileAction.move(directory).run([url], undo: undo)
                                    done(index, true)
                                } catch {
                                    ledger.recordFailure(index, "\(url.lastPathComponent): \(error.localizedDescription)")
                                }
                                continuation.yield(.init(index: index, fraction: 1))
                            }
                        case .device:
                            preconditionFailure("USB copies must use the main actor")
                        }
                    }
                    for await update in updates { report(update) }
                    try await worker.value
                }
            } catch is CancellationError { cancelled = true
            } catch {
                errors.append(error.localizedDescription)
            }
            cancelled = cancelled || copyCancelling
            errors += ledger.errors
            let outcome = ledger.outcome
            let done = outcome.values.filter { $0 }.count
            let skipped = outcome.count - done
            let remaining = request.remaining(excluding: Set(outcome.keys))
            var details = "\(cancelled ? "Отменено. " : "")\(request.moving ? "Перемещено" : "Скопировано"): \(done) из \(request.names.count)."
            if skipped > 0 { details += " Пропущено: \(skipped)." }
            if let remaining { details += " Осталось: \(remaining.names.count)." }
            if !errors.isEmpty {
                details += "\n\n" + errors.prefix(5).joined(separator: "\n")
                if errors.count > 5 { details += "\nЕщё ошибок: \(errors.count - 5)." }
            }
            recordUndo(request.moving ? "перемещение" : "копирование", undo)
            if !transferBackground, !cancelled, remaining != nil { failure = details }
            copyControl = nil
            copyTask = nil
            copyPaused = false
            copyCancelling = false
            transfers.finish(title: "\(request.title): \(request.summary)", destination: directory,
                             message: details, retry: remaining)
            if prompt == nil {
                for pane in [left, right] where !pane.loading { pane.load() }
            }
            runNextTransfer()
        }
    }

    private func resolveTransferConflict(_ target: URL, canReplace: Bool) async -> CopyConflict.Decision {
        while prompt != nil || busy || failure != nil || preview != nil {
            if copyCancelling { return .skip }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return .skip }
        }
        guard !copyCancelling else { return .skip }
        return Self.copyConflictDecision(for: target, canReplace: canReplace)
    }

    private func transferView(_ request: TransferRequest, background: (() -> Void)? = nil) -> some View {
        CopyProgressView(names: request.names, destination: request.destination, progress: transferProgress,
                         fromDevice: request.fromDevice, moving: request.moving,
                         paused: copyPaused, cancelling: copyCancelling, togglePause: {
            copyPaused.toggle()
            copyControl?.setPaused(copyPaused)
        }, cancel: {
            copyCancelling = true
            copyControl?.cancel()
            copyTask?.cancel()
        }, background: background)
    }

    private var transferQueueButton: some View {
        let inBackground = transferring && transferBackground
        return Button {
            showTransfers.toggle()
        } label: {
            Label {
                Text("Очередь операций")
            } icon: {
                Image(systemName: transferring ? "tray.full.fill" : "tray.full")
                    .foregroundStyle(inBackground ? Color.blue : Color.primary)
                    .symbolEffect(.pulse, options: .repeating,
                                  isActive: inBackground && !copyPaused && !copyCancelling && !reduceMotion)
            }
        }
        .help("Очередь операций: \(transfers.waiting.count) ожидают")
        .popover(isPresented: $showTransfers) { transferPanel }
    }

    private var transferPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Очередь операций").font(.headline)
                Spacer()
                if let current = transfers.active, transferBackground {
                    Button("Вернуть в центр") {
                        guard transfers.active?.id == current.id else { return }
                        showTransfers = false
                        transferBackground = false
                    }
                }
                Button("Очистить историю") { transfers.clearResults() }.disabled(transfers.results.isEmpty)
            }
            if let current = transfers.active { transferView(current.request) }
            if transfers.active == nil && transfers.waiting.isEmpty && transfers.results.isEmpty {
                Text("Нет операций").foregroundStyle(.secondary)
            }
            if !transfers.waiting.isEmpty || !transfers.results.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(transfers.waiting) { job in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("Ожидает: \(job.request.title) · \(job.request.summary)")
                                    Text(job.request.destination.path).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Убрать") { transfers.remove(job.id) }
                            }
                        }
                        ForEach(transfers.results) { result in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(result.title).lineLimit(1)
                                    Spacer()
                                    if let retry = result.retry {
                                        Button("Повторить оставшиеся") { retryTransfer(result.id, request: retry) }
                                    }
                                }
                                Text(result.destination.path).font(.caption).lineLimit(1).truncationMode(.middle)
                                Text(result.message).textSelection(.enabled)
                            }
                            .foregroundStyle(.secondary)
                            Divider()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 245)
            }
        }.padding(14).frame(width: 475)
    }

    private func retryTransfer(_ id: UUID, request: TransferRequest) {
        if case .archive(let archive, _) = request.source {
            showTransfers = false
            retryingArchive = id
            pendingCopy = ([], [], request.names, request.destination, archive)
            prompt = .copy
        } else {
            transfers.retry(id)
            runNextTransfer()
        }
    }

    private static func copyConflictDecision(for target: URL, canReplace: Bool) -> CopyConflict.Decision {
        let alert = NSAlert()
        alert.messageText = "В папке назначения уже есть «\(target.lastPathComponent)»"
        alert.informativeText = canReplace
            ? "Можно заменить существующий объект или сохранить копию под новым именем. При замене папки содержимое не объединяется."
            : "Существующий объект нельзя заменить. Можно сохранить копию под новым именем."
        var decisions: [CopyConflict.Decision] = []
        func add(_ title: String, _ decision: CopyConflict.Decision) -> NSButton {
            decisions.append(decision)
            return alert.addButton(withTitle: title)
        }
        let skip = add("Пропустить", .skip)
        skip.keyEquivalent = "\r"
        _ = add("Пропустить все", .skipAll)
        _ = add("Оставить оба", .keepBoth)
        _ = add("Оставить оба для всех", .keepBothAll)
        if canReplace {
            _ = add("Заменить", .replace)
            _ = add("Заменить все", .replaceAll)
        }
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === alert.window, event.charactersIgnoringModifiers == "\u{1b}" else { return event }
            skip.performClick(nil)
            return nil
        }
        defer { if let escape { NSEvent.removeMonitor(escape) } }
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return decisions.indices.contains(index) ? decisions[index] : .skip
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
                if action == .move {
                    Button("В очередь") {
                        prompt = nil
                        enqueue(.move(active.selected.map(\.id)), to: other.location, background: true)
                    }
                }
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
        case .move:
            enqueue(.move(active.selected.map(\.id)), to: other.location)
            return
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
        case .copy, .preview, .edit, .archive, .extract, .batchRename, .archivePreview, .folderSearch: return
        }
        let urls = active.selected.map(\.id)
        let undo = FileUndoLog()
        execute(onCompletion: {
            switch command {
            case .trash:
                recordUndo("удаление", undo)
                if !undo.steps.isEmpty { Self.playTrashSound() }
            default: break
            }
        }) {
            try operation.run(urls, undo: undo)
        }
    }

    private func historyCommand(redo: Bool) -> FileUndoCommand? {
        guard !busy, !transferring, prompt == nil, failure == nil, preview == nil,
              let batch = (redo ? redoHistory : undoHistory).last else { return nil }
        return FileUndoCommand(title: "\(redo ? "Повторить" : "Отменить") \(batch.operation)") {
            reverseFiles(redo: redo)
        }
    }

    private func recordUndo(_ operation: String, _ log: FileUndoLog) {
        let steps = log.steps
        guard !steps.isEmpty else { return }
        undoHistory.append((operation, steps))
        redoHistory.removeAll()
    }

    private func reverseFiles(redo: Bool) {
        guard !busy, !transferring, let batch = (redo ? redoHistory : undoHistory).last else { return }
        busy = true
        Task {
            let (remaining, inverse, error) = await Task.detached(priority: .userInitiated) { () -> (Int, [FileUndoStep], String?) in
                var inverse: [FileUndoStep] = []
                for index in batch.steps.indices.reversed() {
                    do { inverse.append(try batch.steps[index].reverse()) }
                    catch { return (index + 1, inverse, error.localizedDescription) }
                }
                return (0, inverse, nil)
            }.value
            let pending = (batch.operation, Array(batch.steps.prefix(remaining)))
            let reversed = (batch.operation, inverse)
            if redo {
                redoHistory.removeLast()
                if remaining > 0 { redoHistory.append(pending) }
                if !inverse.isEmpty { undoHistory.append(reversed) }
            } else {
                undoHistory.removeLast()
                if remaining > 0 { undoHistory.append(pending) }
                if !inverse.isEmpty { redoHistory.append(reversed) }
            }
            if let error {
                failedRedo = redo
                failure = "\(redo ? "Не повторено" : "Не отменено") объектов: \(remaining).\n\n\(error)"
            }
            busy = false
            refresh()
            runNextTransfer()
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

    private func execute(onCompletion: (@MainActor () -> Void)? = nil, _ work: @escaping @Sendable () throws -> Void) {
        busy = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated, operation: work).value
            } catch { failure = error.localizedDescription }
            onCompletion?()
            busy = false
            refresh()
            runNextTransfer()
        }
    }
}
