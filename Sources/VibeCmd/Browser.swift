import SwiftUI
import QuickLookThumbnailing
import Files

@MainActor
struct Browser: View {
    @Bindable var model: Pane
    let active: Bool
    var focus: FocusState<Bool?>.Binding
    let side: Bool
    let activate: () -> Void
    let swap: () -> Void
    let open: (Entry) -> Void
    let properties: (Entry) -> Void
    let perform: (Command) -> Void
    @State private var anchor: URL?
    @State private var volumes: [URL] = []

    private enum Columns {
        static let outerInset: CGFloat = 6
        static let innerInset: CGFloat = 7
        static let spacing: CGFloat = 8
        static let icon: CGFloat = 18
        static let size: CGFloat = 72
        static let date: CGFloat = 130
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Фильтр", text: $model.search).textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button("Очистить", systemImage: "xmark.circle.fill") { model.search = "" }.labelStyle(.iconOnly)
                }
            }.font(.callout).buttonStyle(.plain).padding(.horizontal, 12).frame(height: 32)
            Divider()
            HStack(spacing: Columns.spacing) {
                if !model.grid { Color.clear.frame(width: Columns.icon) }
                sortButton(.name)
                sortButton(.size, width: Columns.size)
                sortButton(.date, width: Columns.date)
            }
            .padding(.horizontal, Columns.outerInset + Columns.innerInset)
            .frame(height: 26)
            .background(Color.secondary.opacity(0.06))
            Divider()
            if let error = model.error {
                HStack {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Закрыть", systemImage: "xmark") { model.error = nil }.labelStyle(.iconOnly)
                }.padding(10)
            }
            GeometryReader { geometry in
                contents(model.visible, columns: max(1, Int((geometry.size.width - 16) / 112)))
            }
            Divider()
            HStack {
                Text("Объектов: \(model.entries.count)")
                Spacer()
                if !model.selection.isEmpty {
                    Text("Выбрано: \(model.selection.count)")
                    Text(ByteCountFormatter.string(fromByteCount: model.selected.reduce(0) { $0 + Int64($1.size ?? 0) }, countStyle: .file))
                }
                if model.hidden { Image(systemName: "eye.slash") }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 28)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .simultaneousGesture(TapGesture().onEnded { if !active { activate() } })
        .onAppear { updateVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in updateVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in updateVolumes() }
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

    private var controls: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Домой") { model.load(FileManager.default.homeDirectoryForCurrentUser) }
                Button("Загрузки") { model.load(.downloadsDirectory) }
                Button("Документы") { model.load(.documentsDirectory) }
                Divider()
                ForEach(volumes, id: \.self) { url in
                    Button(url.path == "/" ? "Macintosh HD" : url.lastPathComponent) { model.load(url) }
                }
                Button("Все тома") { model.load(URL(fileURLWithPath: "/Volumes")) }
            } label: { Image(systemName: "externaldrive") }
                .menuStyle(.borderlessButton).fixedSize().help("Папки и диски")
            Button("Назад", systemImage: "chevron.left") { model.load(model.back.last, direction: .previous) }
                .disabled(model.back.isEmpty)
            Button("Вперёд", systemImage: "chevron.right") { model.load(model.forward.last, direction: .next) }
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
            Picker("Вид", selection: $model.grid) {
                Image(systemName: "list.bullet").tag(false)
                Image(systemName: "square.grid.2x2").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 76)
        }
        .buttonStyle(.plain).labelStyle(.iconOnly).padding(.horizontal, 10).frame(height: 42)
        .background(active ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07))
        .overlay(alignment: .top) { if active { Color.accentColor.frame(height: 2) } }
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

    @ViewBuilder
    private func menu(for entry: Entry) -> some View {
        Button("Открыть") { activate(); open(entry) }
        Button("Свойства", systemImage: "info.circle") { activate(); properties(entry) }
        Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.id]) }
        Divider()
        ForEach([Command.rename, .preview, .copy, .move, .archive, .trash]) { action in
            Button(action.rawValue, systemImage: action.icon) {
                activate()
                if !model.selection.contains(entry.id) || action == .rename || action == .preview {
                    model.selection = [entry.id]
                }
                perform(action)
            }
        }
    }

    private func contents(_ items: [Entry], columns: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                         count: model.grid ? columns : 1), spacing: model.grid ? 6 : 1) {
                    ForEach(items) { entry in
                        cell(entry)
                            .onTapGesture {
                                activate()
                                let flags = NSEvent.modifierFlags
                                if flags.contains(.shift), let anchor,
                                   let start = items.firstIndex(where: { $0.id == anchor }),
                                   let end = items.firstIndex(of: entry) {
                                    model.selection = Set(items[min(start, end)...max(start, end)].map(\.id))
                                } else {
                                    if flags.contains(.command) { model.selection.formSymmetricDifference([entry.id]) }
                                    else { model.selection = [entry.id] }
                                    anchor = entry.id
                                }
                            }
                            .simultaneousGesture(TapGesture(count: 2).onEnded {
                                activate()
                                model.selection = [entry.id]
                                open(entry)
                            })
                            .contextMenu { menu(for: entry) }
                    }
                }.padding(Columns.outerInset)
            }
            .id(model.location)
            .overlay {
                if model.loading { ProgressView() }
                else if items.isEmpty && model.error == nil {
                    ContentUnavailableView(model.search.isEmpty ? "Папка пуста" : "Нет совпадений", systemImage: "folder")
                }
            }
            .focusable().focused(focus, equals: side).focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { key in
                switch key.key {
                case .tab: swap()
                case .return: if let item = model.selected.first { open(item) }
                case .space: perform(.preview)
                case .delete: up()
                case "a" where key.modifiers.contains(.command): model.selection = Set(items.map(\.id))
                case .upArrow, .downArrow, .leftArrow, .rightArrow:
                    guard !items.isEmpty else { return .handled }
                    let step = model.grid ? columns : 1
                    let delta = key.key == .upArrow ? -step : key.key == .downArrow ? step : key.key == .leftArrow ? -1 : 1
                    let current = items.firstIndex { model.selection.contains($0.id) }
                    let index = min(items.count - 1, max(0, current.map { $0 + delta } ?? 0))
                    let id = items[index].id
                    model.selection = [id]
                    anchor = id
                    proxy.scrollTo(id)
                default: return .ignored
                }
                return .handled
            }
        }
    }

    private func cell(_ entry: Entry) -> some View {
        let selected = model.selection.contains(entry.id)
        let layout = model.grid ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: Columns.spacing))
        return layout {
            Thumbnail(entry: entry, grid: model.grid).id(model.grid)
                .frame(width: model.grid ? nil : Columns.icon)
            Text(entry.name).lineLimit(model.grid ? 2 : 1).truncationMode(.middle)
                .multilineTextAlignment(model.grid ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: model.grid ? .center : .leading)
            if !model.grid {
                Group {
                    Text(entry.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
                        .frame(width: Columns.size, alignment: .trailing)
                    Text(entry.modified?.formatted(date: .numeric, time: .shortened) ?? "")
                        .frame(width: Columns.date, alignment: .trailing)
                }.font(.caption).lineLimit(1).foregroundStyle(selected && active ? Color.white : .secondary)
            }
        }
        .padding(.horizontal, Columns.innerInset).frame(height: model.grid ? 122 : 26)
        .foregroundStyle(selected && active ? Color.white : .primary)
        .background(selected ? (active ? Color.accentColor : Color.secondary.opacity(0.2)) : .clear,
                    in: RoundedRectangle(cornerRadius: model.grid ? 10 : 5))
        .contentShape(Rectangle())
    }
}

private struct Thumbnail: View {
    let entry: Entry
    let grid: Bool
    @State private var image: NSImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        (image.map { Image(nsImage: $0) } ?? Image(systemName: entry.folder ? "folder.fill" : "doc"))
            .resizable().scaledToFit().frame(width: grid ? 76 : 18, height: grid ? 76 : 18)
            .task(id: entry) {
                image = nil
                let icon = await Task.detached(priority: .utility) { [entry] in
                    NSWorkspace.shared.icon(forFile: entry.id.path)
                }.value
                guard !Task.isCancelled else { return }
                image = icon
                guard grid, !entry.folder else { return }
                let request = QLThumbnailGenerator.Request(fileAt: entry.id, size: CGSize(width: 76, height: 76),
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
