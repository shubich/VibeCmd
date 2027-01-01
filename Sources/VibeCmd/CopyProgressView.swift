import Files
import SwiftUI

struct CopyProgressView: View {
    let names: [String]
    let destination: URL
    let progress: FileCopyProgress
    var fromDevice = false
    var moving = false
    var paused = false
    var cancelling = false
    var togglePause: () -> Void = {}
    var cancel: () -> Void = {}
    var background: (() -> Void)?

    private var pausesAfterObject: Bool { fromDevice || (!progress.isFolder && progress.fraction == nil) }

    private var pauseStatus: String {
        if cancelling { return "Отмена…" }
        if !paused { return "" }
        if pausesAfterObject && progress.fraction != 1 { return "Пауза после текущего объекта" }
        return "На паузе"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(moving ? "Перемещение" : "Копирование", systemImage: moving ? "arrow.right.square" : "doc.on.doc")
                .font(.headline)
            Text("Куда: \(destination.path)")
                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                .help(destination.path)
            if names.count > 1 || progress.isFolder {
                let overall = names.count == 1 ? progress.fraction
                    : (Double(progress.index) + (progress.fraction ?? 0)) / Double(names.count)
                ProgressView(value: overall) {
                    Text("Общий прогресс")
                } currentValueLabel: {
                    HStack {
                        if names.count > 1 {
                            Text("Объект \(progress.index + 1) из \(names.count)")
                        } else {
                            Text(names[progress.index]).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if let overall { percent(overall) }
                    }.monospacedDigit()
                }
            }
            let name = progress.item?.path ?? names[progress.index]
            let fraction = progress.isFolder ? progress.item?.fraction : progress.fraction
            VStack(alignment: .leading, spacing: 4) {
                Text("Текущий объект: \(name)")
                    .lineLimit(1).truncationMode(.middle).help(name)
                ProgressView(value: fraction)
                    .frame(height: 12)
                    .accessibilityLabel("Текущий объект: \(name)")
                Group {
                    if let fraction {
                        percent(fraction).monospacedDigit()
                    } else {
                        Text("Ожидание данных…")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                Text(pauseStatus).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let background { Button("В фоне", action: background) }
                Button(paused ? "Продолжить" : "Пауза", action: togglePause)
                    .disabled(cancelling || (!paused && pausesAfterObject && progress.index == names.count - 1))
                    .help(pausesAfterObject ? "Пауза после текущего объекта" : "Приостановить копирование")
                Button("Отменить", action: cancel).disabled(cancelling)
            }
        }
        .progressViewStyle(.linear)
        .tint(.blue)
        .frame(width: 410, alignment: .leading)
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func percent(_ fraction: Double) -> Text {
        Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
    }
}
