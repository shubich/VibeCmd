import SwiftUI
import UniformTypeIdentifiers
import Files

struct BatchRenameDialog: View {
    private enum Mode: String, CaseIterable {
        case compose = "Собрать имя", replace = "Замена текста", number = "Нумерация", date = "Дата"
    }

    private struct Part: Identifiable {
        enum Kind: String, CaseIterable {
            case original = "Исходное имя", text = "Текст", number = "Нумерация"
        }

        let id = UUID()
        let kind: Kind
        var text = ""
        var start = "1"
        var step = "1"
        var digits = "2"

        var rulePart: BatchRename.NamePart? {
            switch kind {
            case .original: return .original
            case .text: return .text(text)
            case .number:
                guard let start = UInt32(start), let step = UInt32(step), step > 0,
                      let digits = UInt8(digits), (1...12).contains(digits) else { return nil }
                return .number(.init(start: start, step: step, digits: digits))
            }
        }
    }

    private struct PartDrag: Codable, Transferable {
        let id: UUID

        static var transferRepresentation: some TransferRepresentation {
            CodableRepresentation(contentType: UTType(exportedAs: "local.vibecmd.app.rename-part", conformingTo: .data))
        }
    }

    let entries: [Entry]
    let apply: ([BatchRename.Change]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.compose
    @State private var parts = [Part(kind: .original)]
    @State private var formatting = BatchRename.NameFormatting()
    @State private var dropTarget: UUID?
    @State private var search = ""
    @State private var replacement = ""
    @State private var prefix = ""
    @State private var directory: BatchRename.Directory?
    @State private var dates: [URL: String] = [:]
    @State private var datesReady = false
    @State private var error: String?

    var body: some View {
        let components = parts.compactMap(\.rulePart)
        let invalidNumbering = mode == .compose && components.count != parts.count
        let rule: BatchRename.Rule = switch mode {
        case .compose: .compose(components, formatting: formatting)
        case .replace: .replace(search, with: replacement)
        case .number: .number(prefix: prefix)
        case .date: .date
        }
        let changes = entries.enumerated().map { index, entry in
            BatchRename.Change(source: entry.id, name: rule.name(for: entry, index: index,
                                                                 count: entries.count, date: dates[entry.id]))
        }
        let problems = directory?.problems(changes) ?? [:]
        let rows = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.id, $0) })
        VStack(alignment: .leading, spacing: 12) {
            Text("Пакетное переименование").font(.title2.bold())
            Picker("Правило", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            switch mode {
            case .compose:
                composeOptions
            case .replace:
                HStack {
                    TextField("Найти", text: $search)
                    TextField("Заменить на", text: $replacement)
                }
            case .number:
                TextField("Префикс перед номером (необязательно)", text: $prefix)
            case .date:
                Text("Дата съёмки фото или дата изменения, если дата съёмки недоступна.")
                    .foregroundStyle(.secondary)
                if !datesReady { ProgressView().controlSize(.small) }
            }
            Table(entries) {
                TableColumn("Было", value: \.name)
                TableColumn("Станет") { entry in
                    if !invalidNumbering, let index = rows[entry.id] {
                        Text(changes[index].name).foregroundStyle(problems[index] == nil ? Color.primary : .red)
                            .help(problems[index] ?? changes[index].name)
                    }
                }
            }.frame(minHeight: 190)
            if let message = error ?? (invalidNumbering
                ? "Укажите начальный номер (от 0), положительный шаг и от 1 до 12 цифр."
                : problems.min(by: { $0.key < $1.key })?.value) {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Переименовать") { apply(changes) }.keyboardShortcut(.defaultAction)
                    .disabled(directory == nil || invalidNumbering || !problems.isEmpty ||
                              (mode == .date && !datesReady) ||
                              !zip(entries, changes).contains { !$0.name.utf8.elementsEqual($1.name.utf8) })
            }
        }
        .padding(24).frame(width: 650, height: mode == .compose ? 590 : 370)
        .task {
            guard let parent = entries.first?.id.deletingLastPathComponent() else { return }
            do { directory = try await Task.detached { try BatchRename.Directory(parent) }.value }
            catch { self.error = error.localizedDescription }
        }
        .task(id: mode) {
            guard mode == .date, !datesReady else { return }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            var results: [URL: String] = [:]
            for entry in entries {
                if let date = entry.modified { results[entry.id] = formatter.string(from: date) }
                do {
                    try Task.checkCancellation()
                    let captured = entry.folder ? nil : try await MediaInfo.read(entry.id)?.captured
                    if let captured, captured.prefix(10).wholeMatch(of: #/[0-9]{4}:[0-9]{2}:[0-9]{2}/#) != nil {
                        results[entry.id] = captured.prefix(10).replacingOccurrences(of: ":", with: "-")
                    }
                } catch is CancellationError { return }
                catch {
                    // An unreadable media date falls back to the filesystem date.
                    continue
                }
            }
            guard !Task.isCancelled else { return }
            dates = results
            datesReady = true
        }
    }

    private var composeOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Части имени").font(.headline)
                Spacer()
                Menu {
                    ForEach(Part.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { parts.append(Part(kind: kind)) }
                    }
                } label: { Label("Добавить", systemImage: "plus") }
                .fixedSize()
            }
            ScrollView {
                VStack(spacing: 4) {
                    if parts.isEmpty {
                        Text("Добавьте хотя бы одну часть имени.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach($parts) { part in
                        partRow(part)
                    }
                }.padding(4)
            }
            .frame(height: 126)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
            Text("Части склеиваются сверху вниз. Добавьте пробел или «_» в текст, если нужен разделитель. Расширение сохраняется.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Toggle("Убрать лишние пробелы", isOn: $formatting.trimExtraSpaces)
                    .help("Убрать пробелы по краям и оставить по одному между словами")
                Toggle("Пробелы в дефисы", isOn: $formatting.hyphenateSpaces)
                Spacer(minLength: 0)
                Picker("Регистр", selection: $formatting.letterCase) {
                    Text("Не менять").tag(BatchRename.NameFormatting.LetterCase.unchanged)
                    Text("нижний").tag(BatchRename.NameFormatting.LetterCase.lower)
                    Text("ВЕРХНИЙ").tag(BatchRename.NameFormatting.LetterCase.upper)
                }
                .fixedSize()
            }
        }
    }

    private func partRow(_ part: Binding<Part>) -> some View {
        let id = part.wrappedValue.id
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .padding(5)
                .contentShape(Rectangle())
                .draggable(PartDrag(id: id))
                .help("Перетащить часть имени")
            Text(part.wrappedValue.kind.rawValue)
                .frame(width: 100, alignment: .leading)
            switch part.wrappedValue.kind {
            case .original:
                Spacer(minLength: 0)
            case .text:
                TextField("Текст", text: part.text)
            case .number:
                LabeledContent("Старт") { TextField("Старт", text: part.start) }
                LabeledContent("Шаг") { TextField("Шаг", text: part.step) }
                LabeledContent("Цифр") { TextField("Цифр", text: part.digits) }
            }
            Button("Выше", systemImage: "chevron.up") { movePart(id, by: -1) }
                .disabled(parts.first?.id == id).help("Переместить выше")
            Button("Ниже", systemImage: "chevron.down") { movePart(id, by: 1) }
                .disabled(parts.last?.id == id).help("Переместить ниже")
            Button("Удалить часть", systemImage: "minus.circle") { parts.removeAll { $0.id == id } }
                .help("Удалить часть имени")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 4)
        .frame(minHeight: 30)
        .background(dropTarget == id ? Color.accentColor.opacity(0.16) : .clear,
                    in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .dropDestination(for: PartDrag.self) { values, _ in
            guard let source = values.first?.id, source != id,
                  let index = parts.firstIndex(where: { $0.id == id }) else { return false }
            return movePart(source, to: index)
        } isTargeted: { targeted in
            if targeted { dropTarget = id }
            else if dropTarget == id { dropTarget = nil }
        }
    }

    private func movePart(_ id: UUID, by offset: Int) {
        guard let index = parts.firstIndex(where: { $0.id == id }) else { return }
        _ = movePart(id, to: index + offset)
    }

    private func movePart(_ id: UUID, to destination: Int) -> Bool {
        guard parts.indices.contains(destination),
              let source = parts.firstIndex(where: { $0.id == id }), source != destination else { return false }
        let part = parts.remove(at: source)
        parts.insert(part, at: destination)
        return true
    }
}
