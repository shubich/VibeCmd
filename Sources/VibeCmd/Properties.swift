import SwiftUI
import Files

struct Properties: View {
    let entry: Entry
    @Environment(\.dismiss) private var dismiss
    @State private var details: Details?
    @State private var childCount: Result<Int, Error>?
    @State private var folderSize: FolderSize?
    @State private var media: MediaInfo?
    @State private var readingMedia = false
    @State private var failure: String?
    @State private var fieldsHeight: CGFloat = 190

    private struct Details: Sendable {
        let localizedTypeDescription: String?
        let fileSize: Int?
        let creationDate: Date?
        let contentModificationDate: Date?
        let isReadable: Bool?
        let isWritable: Bool?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry.name).font(.headline).textSelection(.enabled).lineLimit(3)
            Divider()
            ScrollView {
                fields.frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        ceil(geometry.size.height)
                    } action: { height in
                        if height > 0 { fieldsHeight = height }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(fieldsHeight, 440))
            if let failure { Text(failure).foregroundStyle(.red) }
            else if details == nil || readingMedia { ProgressView().controlSize(.small) }
            HStack {
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 500).fixedSize(horizontal: false, vertical: true)
        .onExitCommand { dismiss() }
        .task(id: entry.id) {
            let url = entry.id
            do {
                details = try await Task.detached(priority: .userInitiated) {
                    var file = url
                    file.removeAllCachedResourceValues()
                    let values = try file.resourceValues(forKeys: [
                        .localizedTypeDescriptionKey, .fileSizeKey, .creationDateKey,
                        .contentModificationDateKey, .isReadableKey, .isWritableKey
                    ])
                    return Details(localizedTypeDescription: values.localizedTypeDescription,
                                   fileSize: values.fileSize, creationDate: values.creationDate,
                                   contentModificationDate: values.contentModificationDate,
                                   isReadable: values.isReadable, isWritable: values.isWritable)
                }.value
            } catch {
                failure = error.localizedDescription
                return
            }
            guard !Task.isCancelled else { return }
            if entry.folder {
                do { childCount = .success(try await Entry.childCount(in: url)) }
                catch is CancellationError { return }
                catch { childCount = .failure(error) }
                do { folderSize = try await FolderSize.calculate(at: url) }
                catch is CancellationError { return }
                catch { failure = "Не удалось подсчитать размер: \(error.localizedDescription)" }
                return
            }
            readingMedia = true
            defer { readingMedia = false }
            do { media = try await MediaInfo.read(url) }
            catch { failure = "Не удалось прочитать медиаданные: \(error.localizedDescription)" }
        }
    }

    private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
            row("Путь", entry.id.path)
            if let details {
                row("Тип", details.localizedTypeDescription)
                if entry.folder {
                    switch childCount {
                    case .success(let count): row("Элементов", count.formatted())
                    case .failure(let error): row("Элементов", "Недоступно: \(error.localizedDescription)")
                    case nil: row("Элементов", "Подсчёт…")
                    }
                }
                if let bytes = entry.folder ? folderSize?.bytes : details.fileSize {
                    let partial = folderSize?.incomplete == true
                    row(partial ? "Не менее" : "Размер", "\(bytes.formatted()) байт (\(readableSize(bytes)))")
                    if partial {
                        Text("Размер неполный: часть содержимого недоступна.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if entry.folder {
                    row("Размер", failure == nil ? "Подсчёт…" : "Недоступен")
                }
                row("Создан", details.creationDate?.formatted())
                row("Изменён", details.contentModificationDate?.formatted())
                row("Чтение", details.isReadable.map { $0 ? "Да" : "Нет" })
                row("Запись", details.isWritable.map { $0 ? "Да" : "Нет" })
            }
            if let media {
                Text(media.title).font(.headline).padding(.top, 6)
                if let value = media.resolution { row("Разрешение", value) }
                if let value = media.duration { row("Длительность", value) }
                if let value = media.frameRate { row("Частота кадров", value) }
                if let value = media.videoCodec { row("Видеокодек", value) }
                if let value = media.audioCodec { row("Аудиокодек", value) }
                if let value = media.camera { row("Камера", value) }
                if let value = media.lens { row("Объектив", value) }
                if let value = media.exposure { row("Параметры", value) }
                if let value = media.captured { row("Дата съёмки", value) }
            }
        }.textSelection(.enabled)
    }

    private func readableSize(_ bytes: Int) -> String {
        let (divisor, unit): (Double, String) = switch bytes {
        case 1_000_000_000...: (1_000_000_000, "ГБ")
        case 1_000_000...: (1_000_000, "МБ")
        default: (1_000, "КБ")
        }
        let value = (Double(bytes) / divisor).formatted(.number.precision(.fractionLength(0...2)))
        return "\(value) \(unit)"
    }

    private func row(_ title: String, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value ?? "—").fixedSize(horizontal: false, vertical: true)
        }
    }
}
