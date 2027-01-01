import SwiftUI
import QuickLookThumbnailing
import Files

@MainActor
struct Browser: View {
    @Bindable var model: Pane
    let favorites: FavoriteFolders
    let active: Bool
    var focus: FocusState<Bool?>.Binding
    let side: Bool
    let previewedItem: URL?
    let cutPaths: Set<String>
    let activate: () -> Void
    let swap: (() -> Void)?
    let open: (Entry) -> Void
    let properties: (Entry) -> Void
    let perform: (Command) -> Void
    let trashImmediately: () -> Void
    let clipboard: (FilePointer.ClipboardAction) -> Void
    let showDeviceMedia: () -> Void
    let deviceMedia: DeviceMediaView?
    let hideDeviceMedia: () -> Void
    let inactiveTab: InactiveTab?
    @State private var volumes: [URL] = []
    private var appearance = FileAppearance()
    private var iconSize: CGFloat { model.grid ? appearance.thumbnailSize : appearance.listHeight - 8 }
    private var cellHeight: CGFloat { model.grid ? appearance.thumbnailSize + 46 : appearance.listHeight }

    struct InactiveTab: View {
        let side: Bool
        let title: String
        let showsDevice: Bool
        let activate: () -> Void

        var body: some View {
            Button(action: activate) {
                HStack(spacing: 10) {
                    Image(systemName: showsDevice ? "camera" : "folder")
                    Text(title).lineLimit(1).truncationMode(.head)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.secondary.opacity(0.07))
            .accessibilityLabel(side ? "Правая панель" : "Левая панель")
            .accessibilityValue(title)
            .help(title)
        }
    }

    private enum Columns {
        static let outerInset: CGFloat = 6
        static let innerInset: CGFloat = 7
        static let spacing: CGFloat = 8
        static let format: CGFloat = 64
        static let size: CGFloat = 72
        static let date: CGFloat = 130
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let deviceMedia { deviceMedia }
            else { fileContents }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { updateVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in updateVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in updateVolumes() }
    }

    private var fileContents: some View {
        let tileWidth = appearance.thumbnailSize + 36
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Фильтр", text: $model.search).textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button("Очистить", systemImage: "xmark.circle.fill") { model.search = "" }.labelStyle(.iconOnly)
                }
            }.font(.callout).buttonStyle(.plain).padding(.horizontal, 12).frame(height: 32)
            Divider()
            HStack(spacing: Columns.spacing) {
                if !model.grid { Color.clear.frame(width: iconSize) }
                sortButton(.name)
                if appearance.showFileFormat { sortButton(.format, width: Columns.format) }
                sortButton(.size, width: Columns.size)
                sortButton(.date, width: Columns.date)
            }
            .padding(.horizontal, Columns.outerInset + Columns.innerInset)
            .frame(height: 26)
            .background(Color.secondary.opacity(0.06))
            Divider()
            if let offlineFolder = model.offlineFolder {
                HStack {
                    Label("Папка недоступна: \(offlineFolder.path)", systemImage: "externaldrive.badge.exclamationmark")
                        .lineLimit(1).truncationMode(.head).help(offlineFolder.path)
                    Spacer()
                    Button("Повторить") { model.retryOfflineFolder() }.disabled(model.loading)
                }
                .font(.callout).foregroundStyle(.secondary).padding(10)
            }
            if let error = model.error {
                HStack {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Закрыть", systemImage: "xmark") { model.error = nil }.labelStyle(.iconOnly)
                }.padding(10)
            }
            GeometryReader { geometry in
                contents(model.visible, columns: Self.gridColumns(for: geometry.size.width, tileWidth: tileWidth),
                         height: geometry.size.height)
            }
            .onGeometryChange(for: Int.self) { geometry in
                Self.gridColumns(for: geometry.size.width, tileWidth: tileWidth)
            } action: { columns in
                model.gridColumns = columns
            }
            Divider()
            HStack {
                Text("Объектов: \(model.entries.count)")
                if model.readOnly { Label("Только чтение", systemImage: "lock") }
                Spacer()
                if !model.selection.isEmpty {
                    Text("Выбрано: \(model.selection.count)")
                    Text(ByteCountFormatter.string(fromByteCount: model.selected.reduce(0) { $0 + Int64($1.size ?? 0) }, countStyle: .file))
                }
                if model.hidden { Image(systemName: "eye.slash") }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 28)
        }
    }

    private nonisolated static func gridColumns(for width: CGFloat, tileWidth: CGFloat) -> Int {
        max(1, Int((width - 16) / tileWidth))
    }

    private func sortButton(_ order: Order, width: CGFloat? = nil) -> some View {
        Button { model.sort(by: order) } label: {
            HStack(spacing: 2) {
                Text(order.rawValue)
                if model.order == order {
                    Image(systemName: model.ascending ? "chevron.up" : "chevron.down")
                        .imageScale(.small)
                }
            }
            .frame(minWidth: width, maxWidth: width ?? .infinity, alignment: order == .name ? .leading : .trailing)
            .contentShape(Rectangle())
        }
        .font(.callout).buttonStyle(.plain)
        .foregroundStyle(order == model.order ? Color.accentColor : .secondary)
    }

    private func updateVolumes() {
        volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
    }

    private var header: some View {
        Group {
            if let inactiveTab {
                GeometryReader { geometry in
                    let width = geometry.size.width / 2
                    HStack(spacing: 0) {
                        if side { inactiveTab.frame(width: width) }
                        controls.frame(width: width)
                        if !side { inactiveTab.frame(width: width) }
                    }
                }
            } else {
                controls
            }
        }
        .frame(height: 42)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Домой") { selectFolder(FileManager.default.homeDirectoryForCurrentUser) }
                Button("Загрузки") { selectFolder(.downloadsDirectory) }
                Button("Документы") { selectFolder(.documentsDirectory) }
                Divider()
                ForEach(volumes, id: \.self) { url in
                    Button(url.path == "/" ? "Macintosh HD" : url.lastPathComponent) { selectFolder(url) }
                }
                Button("Все тома") { selectFolder(URL(fileURLWithPath: "/Volumes")) }
                Divider()
                Button("Фото и видео с USB-устройства…", systemImage: "camera", action: showDeviceMedia)
            } label: { Image(systemName: "externaldrive") }
                .menuStyle(.borderlessButton).fixedSize().help("Папки и диски")
            favoritesMenu
            if deviceMedia != nil {
                Button("Вернуться к папке", systemImage: "chevron.left", action: hideDeviceMedia)
                Label("Фото и видео с USB-устройства", systemImage: "camera")
                    .labelStyle(.titleAndIcon).fontWeight(.semibold).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                fileControls
            }
        }
        .buttonStyle(.plain).labelStyle(.iconOnly).padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(active ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07))
        .overlay(alignment: .top) { if active { Color.accentColor.frame(height: 2) } }
    }

    private var favoritesMenu: some View {
        let pinned = deviceMedia == nil && !model.readOnly && favorites.contains(model.location)
        return Menu {
            Button(pinned ? "Убрать текущую папку из избранного" : "Добавить текущую папку в избранное",
                   systemImage: pinned ? "star.slash" : "star") { favorites.toggle(model.location) }
                .disabled(model.readOnly || deviceMedia != nil || model.loading)
            if !favorites.paths.isEmpty {
                Divider()
                ForEach(favorites.paths, id: \.self) { path in
                    Button(path) {
                        activate()
                        selectFolder(URL(fileURLWithPath: path, isDirectory: true))
                    }
                }
                Divider()
                Menu("Удалить из избранного", systemImage: "star.slash") {
                    ForEach(favorites.paths, id: \.self) { path in
                        Button(path) { favorites.remove(path) }
                    }
                }
            }
        } label: {
            Image(systemName: pinned ? "star.fill" : "star")
        }
        .menuStyle(.borderlessButton).fixedSize().help("Избранное").accessibilityLabel("Избранное")
    }

    private var fileControls: some View {
        Group {
            Button("Назад", systemImage: "chevron.left") { model.navigate(.previous) }
                .disabled(model.back.isEmpty)
            Button("Вперёд", systemImage: "chevron.right") { model.navigate(.next) }
                .disabled(model.forward.isEmpty)
            Button("Вверх", systemImage: "arrow.up") { up() }.disabled(model.location.path == "/")
            Menu {
                ForEach(ancestors, id: \.self) { url in Button(url.path) { model.load(url) } }
                Divider()
                Button("Перейти к папке…") { activate(); perform(.path) }
            } label: {
                Text(model.location.path).lineLimit(1).truncationMode(.head).fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.menuStyle(.borderlessButton).help(model.location.path)
            Button("Копировать путь", systemImage: "link") { copyPath(model.location) }
                .fixedSize().help("Копировать путь")
            Picker("Вид", selection: $model.grid) {
                Image(systemName: "list.bullet").tag(false)
                Image(systemName: "square.grid.2x2").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 76)
        }
    }

    private func selectFolder(_ url: URL) {
        if deviceMedia != nil { hideDeviceMedia() }
        model.load(url)
    }

    private var ancestors: [URL] {
        var url = model.location
        var result = [url]
        while url.path != "/" {
            let parent = url.deletingLastPathComponent()
            if parent == url { break }
            result.append(parent)
            url = parent
        }
        return result
    }

    private func up() {
        if model.location.path != "/" { model.load(model.location.deletingLastPathComponent()) }
    }

    private func menu(for entry: Entry?) -> NSMenu? {
        activate()
        let menu = NSMenu()
        guard let entry else {
            model.replaceSelection([])
            let directory = model.location
            if model.readOnly {
                menu.addItem(copyPathItem(for: directory))
                return menu
            }
            for action in [Command.create, .createText] {
                let item = FileMenuItem(action.rawValue) { perform(action) }
                item.image = NSImage(systemSymbolName: action.icon, accessibilityDescription: nil)
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(FileMenuItem("Свойства") { properties(Entry(directory: directory)) })
            menu.addItem(FileMenuItem("Показать в Finder") {
                if !NSWorkspace.shared.open(directory) {
                    model.error = "Не удалось открыть папку в Finder: \(directory.path)"
                }
            })
            menu.addItem(copyPathItem(for: directory))
            addEjectItem(to: menu, for: directory)
            return menu
        }
        model.selectContext(entry.id)
        if model.readOnly {
            menu.addItem(FileMenuItem(entry.folder ? "Открыть" : "Быстрый просмотр") { open(entry) })
            menu.addItem(FileMenuItem(Command.copy.rawValue) { perform(.copy) })
            menu.addItem(FileMenuItem("На уровень выше") { up() })
            menu.addItem(copyPathItem(for: entry.id))
            return menu
        }
        menu.addItem(FileMenuItem("Открыть") { open(entry) })
        menu.addItem(FileMenuItem("Свойства") { properties(entry) })
        menu.addItem(FileMenuItem("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.id]) })
        menu.addItem(copyPathItem(for: entry.id))
        if entry.folder { addEjectItem(to: menu, for: entry.id) }
        menu.addItem(.separator())
        let archiveAction: Command = model.selectedArchive == nil ? .archive : .extract
        for action in [Command.rename, .preview, .copy, .move, archiveAction, .trash] {
            let title = action == .rename && model.selection.contains(entry.id) && model.selection.count > 1
                ? Command.batchRename.rawValue : action.rawValue
            let item = FileMenuItem(title) {
                if action == .preview { model.select(entry.id) }
                perform(action)
            }
            item.image = NSImage(systemSymbolName: action.icon, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    nonisolated static func isEjectableVolume(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.isVolumeKey, .isSymbolicLinkKey,
                                                          .volumeIsRemovableKey, .volumeIsEjectableKey]),
              info.isVolume == true, info.isSymbolicLink == false else { return false }
        return info.volumeIsRemovable == true || info.volumeIsEjectable == true
    }

    private func addEjectItem(to menu: NSMenu, for url: URL) {
        guard Self.isEjectableVolume(url) else { return }
        let item = FileMenuItem("Извлечь") {
            let volume = URL(fileURLWithPath: url.path, isDirectory: true)
            guard Self.isEjectableVolume(volume) else {
                model.error = "Том «\(url.lastPathComponent)» больше недоступен для извлечения."
                return
            }
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) }
            catch { model.error = "Не удалось извлечь «\(volume.lastPathComponent)»: \(error.localizedDescription)" }
        }
        item.image = NSImage(systemSymbolName: "eject", accessibilityDescription: nil)
        menu.addItem(item)
    }

    private func copyPathItem(for url: URL) -> NSMenuItem {
        let item = FileMenuItem("Копировать путь") { copyPath(url) }
        item.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        return item
    }

    private func copyPath(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.setString(url.path, forType: .string) {
            model.error = "Не удалось скопировать путь в буфер обмена."
        }
    }

    private func contents(_ items: [Entry], columns: Int, height: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                         count: model.grid ? columns : 1), spacing: model.grid ? 6 : 1) {
                    ForEach(items) { entry in
                        cell(entry)
                            .anchorPreference(key: FileBounds.self, value: .bounds) { [entry.id: $0] }
                    }
                }
                .background {
                    if !model.grid && appearance.alternateRows {
                        let height = cellHeight
                        Canvas { context, size in
                            for y in stride(from: height + 1, to: size.height, by: 2 * (height + 1)) {
                                let rect = CGRect(x: 0, y: y, width: size.width, height: height)
                                context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(.secondary.opacity(0.07)))
                            }
                        }
                    }
                }
                .padding(Columns.outerInset)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
                .overlayPreferenceValue(FileBounds.self) { anchors in
                    GeometryReader { geometry in
                        FilePointer(layout: FileFrames(frames: anchors.mapValues { geometry[$0] }),
                                    model: model, activate: activate, isListFocused: { active && focus.wrappedValue == side },
                                    trashSelection: { perform(.trash) }, trashImmediately: trashImmediately,
                                    clipboard: clipboard, open: open, menu: menu)
                    }
                }
            }
            .id(model.location)
            .overlay {
                if model.loading { ProgressView() }
                else if items.isEmpty && model.error == nil {
                    ContentUnavailableView(model.search.isEmpty ? "Папка пуста" : "Нет совпадений", systemImage: "folder")
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: model.location) { _, _ in
                if let id = model.selected.first?.id { proxy.scrollTo(id) }
            }
            .onChange(of: previewedItem) { _, id in if let id { proxy.scrollTo(id) } }
            .focusable().focused(focus, equals: side).focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { key in
                switch key.key {
                case .tab:
                    guard let swap else { return .ignored }
                    swap()
                case .return: if let item = model.selected.first { open(item) }
                case .space: perform(.preview)
                case .deleteForward:
                    if !model.readOnly && !model.selection.isEmpty && key.phase == .down { perform(.trash) }
                case .upArrow where key.modifiers.contains(.command): up()
                case .upArrow, .downArrow, .leftArrow, .rightArrow:
                    guard !items.isEmpty else { return .handled }
                    let step = model.grid ? columns : 1
                    let delta = key.key == .upArrow ? -step : key.key == .downArrow ? step : key.key == .leftArrow ? -1 : 1
                    if let id = model.moveCursor(by: delta, extending: key.modifiers.contains(.shift)) {
                        proxy.scrollTo(id)
                    }
                default: return .ignored
                }
                return .handled
            }
        }
    }

    private func cell(_ entry: Entry) -> some View {
        let selected = model.selection.contains(entry.id)
        let cut = !model.readOnly && !cutPaths.isEmpty && cutPaths.contains(entry.id.standardizedFileURL.path)
        let itemOpacity = cut ? 0.55 : 1.0
        let layout = model.grid ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: Columns.spacing))
        let title = !model.grid && appearance.showFileFormat ? entry.nameWithoutExtension : entry.name
        return layout {
            Thumbnail(entry: entry, size: iconSize, preview: model.grid && appearance.showPreviews,
                      archived: model.readOnly)
                .id(model.grid && appearance.showPreviews ? iconSize : 0)
                .opacity(itemOpacity)
            Text(title).lineLimit(model.grid ? 2 : 1).truncationMode(.middle)
                .help(entry.name)
                .font(model.grid ? .body : .system(size: appearance.listFont))
                .multilineTextAlignment(model.grid ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: model.grid ? .center : .leading)
                .opacity(itemOpacity)
                .accessibilityValue(cut ? "Вырезано" : "")
            if !model.grid {
                Group {
                    if appearance.showFileFormat {
                        Text(entry.format ?? "—").truncationMode(.tail)
                            .frame(width: Columns.format, alignment: .trailing)
                    }
                    Text(entry.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
                        .frame(width: Columns.size, alignment: .trailing)
                    Text(entry.modified?.formatted(date: .numeric, time: .shortened) ?? "")
                        .frame(width: Columns.date, alignment: .trailing)
                }.font(.system(size: appearance.listFont - 2)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(selected && active ? Color.white : .secondary)
            }
        }
        .padding(.horizontal, Columns.innerInset).frame(height: cellHeight)
        .foregroundStyle(selected && active ? Color.white : .primary)
        .background(selected ? (active ? Color.accentColor : Color.secondary.opacity(0.2)) : .clear,
                    in: RoundedRectangle(cornerRadius: model.grid ? 10 : 5))
        .contentShape(Rectangle())
    }
}

struct PaneActivation: NSViewRepresentable {
    let leftWidth: CGFloat
    let dividerWidth: CGFloat
    let activate: (Bool) -> Void

    static func rightSide(at point: CGPoint, in bounds: CGRect, leftWidth: CGFloat, dividerWidth: CGFloat) -> Bool? {
        guard bounds.contains(point) else { return nil }
        let x = point.x - bounds.minX
        if x < leftWidth { return false }
        if x >= leftWidth + dividerWidth { return true }
        return nil
    }

    func makeNSView(context: Context) -> Surface { Surface() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.leftWidth = leftWidth
        view.dividerWidth = dividerWidth
        view.activate = context.environment.isEnabled ? activate : nil
    }

    final class Surface: NSView {
        var leftWidth: CGFloat = 0
        var dividerWidth: CGFloat = 0
        var activate: ((Bool) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                      window.contentLayoutRect.contains(event.locationInWindow),
                      let side = PaneActivation.rightSide(at: self.convert(event.locationInWindow, from: nil),
                                                          in: self.bounds, leftWidth: self.leftWidth,
                                                          dividerWidth: self.dividerWidth)
                else { return event }
                self.activate?(side)
                return event
            }
        }
    }
}

private struct Thumbnail: View {
    let entry: Entry
    let size: CGFloat
    let preview: Bool
    let archived: Bool
    @State private var image: NSImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        (image.map { Image(nsImage: $0) } ?? Image(systemName: entry.folder ? "folder.fill" : "doc"))
            .resizable().scaledToFit().frame(width: size, height: size)
            .task(id: entry) {
                image = nil
                guard !archived else { return }
                let icon = await Task.detached(priority: .utility) { [entry] in
                    NSWorkspace.shared.icon(forFile: entry.id.path)
                }.value
                guard !Task.isCancelled else { return }
                image = icon
                guard preview, !entry.folder else { return }
                let request = QLThumbnailGenerator.Request(fileAt: entry.id, size: CGSize(width: size, height: size),
                                                           scale: scale, representationTypes: .thumbnail)
                do {
                    let thumbnail = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                    if !Task.isCancelled { image = thumbnail.nsImage }
                } catch {
                    // Quick Look has no thumbnail provider for some file types; keep the system icon.
                }
            }
    }
}
