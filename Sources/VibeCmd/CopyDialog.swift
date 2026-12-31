import SwiftUI

struct CopyDialog: View {
    let names: [String]
    let directory: URL
    let fromArchive: Bool
    let copy: (URL, String?, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: String
    @State private var error: String?
    @State private var password = ""

    init(names: [String], directory: URL, fromArchive: Bool, copy: @escaping (URL, String?, Bool) -> Void) {
        self.names = names
        self.directory = directory
        self.copy = copy
        self.fromArchive = fromArchive
        _path = State(initialValue: directory.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Копировать", systemImage: Command.copy.icon).font(.title2.bold())
            Text(names.count == 1 ? names[0] : "Выбрано объектов: \(names.count)")
                .lineLimit(1).truncationMode(.middle)
            HStack {
                TextField("Папка назначения", text: $path)
                Button("Обзор…", action: browse)
            }
            if fromArchive { SecureField("Пароль архива (если нужен)", text: $password) }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("В очередь") { confirm(background: true) }.disabled(destination == nil)
                Button("ОК") { confirm(background: false) }.keyboardShortcut(.defaultAction)
                    .disabled(destination == nil)
            }
        }
        .padding(24).frame(width: 440)
        .onChange(of: path) { error = nil }
    }

    private var destination: URL? {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true,
                   relativeTo: directory).standardizedFileURL
    }

    private func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func confirm(background: Bool) {
        guard let destination, isFolder(destination) else {
            error = "Укажите существующую папку назначения."
            return
        }
        copy(destination, password.isEmpty ? nil : password, background)
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.title = "Выбрать папку назначения"
        panel.prompt = "Выбрать"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination.flatMap { isFolder($0) ? $0 : nil } ?? directory
        if panel.runModal() == .OK, let folder = panel.url {
            path = folder.path
        }
    }
}
