import SwiftUI
import Files

struct ArchiveDialog: View {
    let sources: [URL]
    let directory: URL
    let create: (ArchiveJob) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var format = ArchiveFormat.zip
    @State private var strength = 2.0
    @State private var encrypted = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var missingRAR = false

    private let levels = ["Без сжатия", "Быстро", "Обычно", "Сильно", "Максимум"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Создать архив", systemImage: "archivebox").font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) {
                Text("Выбрано объектов: \(sources.count)").foregroundStyle(.secondary)
                HStack {
                    TextField("Путь к архиву", text: $path)
                    FolderButton(path: $path, destination: destination)
                    Picker("Формат", selection: $format) {
                        ForEach(ArchiveFormat.allCases, id: \.self) { type in
                            Text(type.rawValue.uppercased()).tag(type)
                        }
                    }
                    .labelsHidden().frame(width: 88).disabled(encrypted)
                    .onChange(of: format) { old, new in
                        if path.lowercased().hasSuffix(".\(old.rawValue)") {
                            path = String(path.dropLast(old.rawValue.count)) + new.rawValue
                        }
                        missingRAR = new == .rar && ArchiveFormat.rarExecutable == nil
                    }
                }
            }
            if missingRAR {
                Text("Для создания RAR нужна утилита rar от RARLAB в /usr/local/bin или /opt/homebrew/bin.")
                    .foregroundStyle(.secondary)
            } else if format == .tar {
                Text("TAR объединяет файлы без сжатия.").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Уровень сжатия").fontWeight(.medium)
                    Slider(value: $strength, in: 0...4, step: 1).padding(.horizontal, 34)
                    HStack(spacing: 0) {
                        ForEach(levels.indices, id: \.self) { index in
                            Text(levels[index]).font(.caption).frame(maxWidth: .infinity)
                                .foregroundStyle(Int(strength) == index ? Color.accentColor : .secondary)
                        }
                    }
                }
            }
            if format == .zip {
                Toggle("Защитить паролем (AES-256)", isOn: $encrypted)
                if encrypted {
                    HStack {
                        SecureField("Пароль", text: $password)
                        SecureField("Повторите пароль", text: $confirmation)
                    }
                    if !confirmation.isEmpty && password != confirmation {
                        Text("Пароли не совпадают").foregroundStyle(.red)
                    }
                    Text("Имена файлов остаются видны. Для распаковки нужна поддержка ZIP AES.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Создать") {
                    let job = ArchiveJob(sources: sources, target: destination, format: format,
                                         level: Compression.allCases[Int(strength)], password: encrypted ? password : nil)
                    create(job)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(missingRAR || path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          path.hasSuffix("/") || (encrypted && (password.isEmpty || password != confirmation)))
            }
        }
        .padding(24).frame(width: 520)
        .onAppear {
            let name = sources.count == 1 ? sources[0].lastPathComponent : "Архив"
            path = directory.appendingPathComponent(name + ".zip", isDirectory: false).path
        }
    }

    private var destination: URL {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath,
                      isDirectory: false, relativeTo: directory).standardizedFileURL
        return url.pathExtension.lowercased() == format.rawValue ? url : url.appendingPathExtension(format.rawValue)
    }
}

private struct FolderButton: View {
    @Binding var path: String
    let destination: URL

    var body: some View {
        Button("Выбрать папку", systemImage: "folder") { chooseFolder() }
            .labelStyle(.iconOnly).help("Выбрать родительскую папку")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination.deletingLastPathComponent()
        if panel.runModal() == .OK, let folder = panel.url {
            path = folder.appendingPathComponent(destination.lastPathComponent, isDirectory: false).path
        }

    }
}

struct ExtractionDialog: View {
    let source: URL
    let extract: (URL, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var password = ""

    private var destination: URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true,
            relativeTo: source.deletingLastPathComponent()).standardizedFileURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Распаковать архив", systemImage: "shippingbox").font(.title2.bold())
            Text(source.lastPathComponent).lineLimit(2).truncationMode(.middle)
            VStack(alignment: .leading, spacing: 6) {
                Text("Новая папка")
                HStack {
                    TextField("Путь к новой папке", text: $path)
                    FolderButton(path: $path, destination: destination)
                }
                Text("Существующие папки не перезаписываются.").font(.caption).foregroundStyle(.secondary)
            }
            if source.pathExtension.lowercased() != "tar" {
                SecureField("Пароль, если архив защищён", text: $password)
            }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Распаковать") { extract(destination, password.isEmpty ? nil : password) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24).frame(width: 520)
        .onAppear { path = source.deletingPathExtension().path }
    }
}
