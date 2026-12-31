import SwiftUI
import Files

struct BatchRenameDialog: View {
    private enum Mode: String, CaseIterable {
        case replace = "Замена текста", number = "Нумерация", date = "Дата"
    }

    let entries: [Entry]
    let apply: ([BatchRename.Change]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.replace
    @State private var search = ""
    @State private var replacement = ""
    @State private var prefix = ""
    @State private var directory: BatchRename.Directory?
    @State private var dates: [URL: String] = [:]
    @State private var datesReady = false
    @State private var error: String?

    var body: some View {
        let rule: BatchRename.Rule = switch mode {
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
                    if let index = rows[entry.id] {
                        Text(changes[index].name).foregroundStyle(problems[index] == nil ? Color.primary : .red)
                            .help(problems[index] ?? changes[index].name)
                    }
                }
            }.frame(minHeight: 190)
            if let message = error ?? problems.min(by: { $0.key < $1.key })?.value {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Переименовать") { apply(changes) }.keyboardShortcut(.defaultAction)
                    .disabled(directory == nil || !problems.isEmpty ||
                              (mode == .date && !datesReady) ||
                              !zip(entries, changes).contains { !$0.name.utf8.elementsEqual($1.name.utf8) })
            }
        }
        .padding(24).frame(width: 630, height: 370)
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
}
