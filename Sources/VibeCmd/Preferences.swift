import SwiftUI

struct FileAppearance: DynamicProperty {
    @AppStorage("thumbnailSize") var thumbnailSize = 76.0
    @AppStorage("listHeight") var listHeight = 26.0
    @AppStorage("listFont") var listFont = 13.0
    @AppStorage("showPreviews") var showPreviews = true
    @AppStorage("alternateRows") var alternateRows = false
    @AppStorage("showMediaFormat") var showFileFormat = false
}

struct Preferences: View {
    private var appearance = FileAppearance()

    var body: some View {
        Form {
            Section("Сетка") {
                slider("Размер миниатюр", appearance.$thumbnailSize, 44...172, step: 8)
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
                    appearance.thumbnailSize = 76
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
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: range, step: step).frame(width: 160)
            Text("\(Int(value.wrappedValue)) пт").monospacedDigit().frame(width: 54, alignment: .trailing)
        }
    }
}
