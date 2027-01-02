import Carbon.HIToolbox
import SwiftUI

struct FileAppearance: DynamicProperty {
    static let thumbnailRange = 44.0...172.0
    static let thumbnailStep = 8.0
    static let defaultThumbnailSize = 76.0

    @AppStorage("thumbnailSize") var thumbnailSize = Self.defaultThumbnailSize
    @AppStorage("listHeight") var listHeight = 26.0
    @AppStorage("listFont") var listFont = 13.0
    @AppStorage("showPreviews") var showPreviews = true
    @AppStorage("alternateRows") var alternateRows = false
    @AppStorage("showMediaFormat") var showFileFormat = false

    static func resizedThumbnail(_ size: Double, larger: Bool) -> Double {
        let next = size + (larger ? 2 : -2) * thumbnailStep
        return min(max(next, thumbnailRange.lowerBound), thumbnailRange.upperBound)
    }
}

struct ThumbnailCommands: Commands {
    private var appearance = FileAppearance()

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Увеличить миниатюры") { resize(larger: true) }
                .keyboardShortcut("+")
            Button("Уменьшить миниатюры") { resize(larger: false) }
                .keyboardShortcut("-")
        }
    }

    private func resize(larger: Bool) {
        appearance.thumbnailSize = FileAppearance.resizedThumbnail(appearance.thumbnailSize, larger: larger)
    }
}

struct Preferences: View {
    private var appearance = FileAppearance()

    var body: some View {
        Form {
            Section("Сетка") {
                slider("Размер миниатюр", appearance.$thumbnailSize,
                       FileAppearance.thumbnailRange, step: FileAppearance.thumbnailStep)
                Toggle("Предпросмотр вместо значков файлов", isOn: appearance.$showPreviews)
            }
            Section("Список") {
                slider("Высота строки", appearance.$listHeight, 22...46, step: 2)
                slider("Размер шрифта", appearance.$listFont, 11...17, step: 1)
                Toggle("Чередовать фон строк", isOn: appearance.$alternateRows)
                Toggle("Показывать колонку «Формат»", isOn: appearance.$showFileFormat)
            }
            Section {
                Button("Восстановить стандартные настройки") {
                    appearance.thumbnailSize = FileAppearance.defaultThumbnailSize
                    appearance.listHeight = 26
                    appearance.listFont = 13
                    appearance.showPreviews = true
                    appearance.alternateRows = false
                    appearance.showFileFormat = false
                }
            } footer: {
                Text("Изменения сразу применяются к обеим панелям.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 450, height: 420)
        .background(SettingsEscapeShortcut())
    }

    private struct SettingsEscapeShortcut: NSViewRepresentable {
        func makeNSView(context: Context) -> Monitor { Monitor() }
        func updateNSView(_ view: Monitor, context: Context) {}

        final class Monitor: NSView {
            private var token: Any?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let token { NSEvent.removeMonitor(token) }
                token = nil
                guard window != nil else { return }
                token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let window = self?.window, event.window === window, window.attachedSheet == nil,
                          event.keyCode == kVK_Escape,
                          event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                    else { return event }
                    if !event.isARepeat { window.performClose(nil) }
                    return nil
                }
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: range, step: step).frame(width: 160)
            Text("\(Int(value.wrappedValue)) пт").monospacedDigit().frame(width: 54, alignment: .trailing)
        }
    }
}
