import Files
import SwiftUI

struct FolderSearchDialog: View {
    let root: URL
    let hidden: Bool
    let reveal: (Entry) -> Void
    let copy: ([Entry]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var format = ""
    @State private var minSize = ""
    @State private var maxSize = ""
    @State private var useFrom = false
    @State private var useTo = false
    @State private var fromDate = Date()
    @State private var toDate = Date()
    @State private var result: FolderSearch.Result?
    @State private var selection: Set<URL> = []
    @State private var preview: URL?
    @State private var error: String?
    @State private var worker: Task<FolderSearch.Result, Error>?
    @State private var token = UUID()
    @State private var columns = TableColumnCustomization<Entry>()
    @FocusState private var nameFocused: Bool
    private var appearance = FileAppearance()

    private var selected: [Entry] { result?.matches.filter { selection.contains($0.id) } ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Поиск по подпапкам").font(.title2.bold())
            Text(root.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(root.path)
            HStack {
                TextField("Имя содержит", text: $name).focused($nameFocused)
                TextField("Формат (например, JPG)", text: $format)
            }
            HStack {
                TextField("Размер от, МиБ", text: $minSize)
                TextField("Размер до, МиБ", text: $maxSize)
            }
            HStack {
                Toggle("Изменён с", isOn: $useFrom)
                DatePicker("Изменён с", selection: $fromDate, displayedComponents: .date).labelsHidden().disabled(!useFrom)
                Toggle("по", isOn: $useTo)
                DatePicker("Изменён по", selection: $toDate, displayedComponents: .date).labelsHidden().disabled(!useTo)
                Spacer()
                if worker != nil {
                    ProgressView().controlSize(.small)
                    Button("Остановить", action: stop)
                } else {
                    Button("Найти", action: start).keyboardShortcut(.defaultAction)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            if let result {
                Text(result.limited ? "Первые \(FolderSearch.limit) совпадений. Уточните фильтр." :
                        "Найдено: \(result.matches.count)")
                    .font(.caption).foregroundStyle(.secondary)
                if let detail = result.firstError {
                    Text("Пропущено из-за ошибок доступа или чтения: \(result.errors). \(detail)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).help(detail)
                }
            }
            Table(result?.matches ?? [], selection: $selection, columnCustomization: $columns) {
                TableColumn("Имя") { entry in
                    Text(appearance.showFileFormat ? entry.nameWithoutExtension : entry.name).help(entry.name)
                }
                TableColumn("Папка") { entry in
                    let path = entry.id.deletingLastPathComponent().path
                    Text(path).truncationMode(.middle).help(path)
                }
                TableColumn("Формат") { Text($0.format ?? "") }.width(62).customizationID("format")
                TableColumn("Размер") { entry in
                    Text(entry.size.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "")
                }.width(90)
                TableColumn("Изменён") { entry in
                    Text(entry.modified?.formatted(date: .numeric, time: .omitted) ?? "")
                }.width(90)
            }
            HStack {
                Button("Открыть папку") { if let entry = selected.first { reveal(entry) } }
                    .disabled(selection.count != 1)
                Button("Быстрый просмотр") { preview = selected.first?.id }
                    .disabled(selection.count != 1 || selected.first?.folder != false)
                Button("Копировать…") { copy(selected) }.disabled(selection.isEmpty)
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 820, height: 500)
        .quickLookPreview($preview)
        .onAppear { nameFocused = true }
        .onChange(of: appearance.showFileFormat, initial: true) { _, visible in
            columns[visibility: "format"] = visible ? .visible : .hidden
        }
        .onDisappear { stop() }
    }

    private func stop() {
        token = UUID()
        worker?.cancel()
        worker = nil
    }

    private func start() {
        let calendar = Calendar.current
        let first = useFrom ? calendar.startOfDay(for: fromDate) : nil
        let last = useTo ? calendar.startOfDay(for: toDate) : nil
        if let first, let last, first > last {
            error = "Начальная дата должна быть не позже конечной."
            return
        }
        let minimum = bytes(minSize)
        let maximum = bytes(maxSize)
        guard (minimum != nil || minSize.isEmpty), (maximum != nil || maxSize.isEmpty),
              (minimum ?? 0) <= (maximum ?? Int.max) else {
            error = "Укажите размер целым числом МиБ: от меньшего к большему."
            return
        }
        let ext = format.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "." })
        guard ext.allSatisfy({ $0.isLetter || $0.isNumber }), format.isEmpty || !ext.isEmpty else {
            error = "Введите одно расширение, например JPG."
            return
        }
        let search = FolderSearch(root: root, hidden: hidden, name: name, format: String(ext),
                                  minBytes: minimum, maxBytes: maximum, modifiedFrom: first,
                                  modifiedBefore: last.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) })
        result = nil
        selection = []
        error = nil
        let request = UUID()
        token = request
        let task = Task.detached(priority: .userInitiated) { try search.run() }
        worker = task
        Task {
            defer { if token == request { worker = nil } }
            do {
                let found = try await task.value
                if token == request { result = found }
            } catch is CancellationError {
            } catch {
                if token == request { self.error = error.localizedDescription }
            }
        }
    }

    private func bytes(_ value: String) -> Int? {
        guard let number = Int(value.trimmingCharacters(in: .whitespaces)), number >= 0 else { return nil }
        let (bytes, overflow) = number.multipliedReportingOverflow(by: 1_048_576)
        return overflow ? nil : bytes
    }
}
