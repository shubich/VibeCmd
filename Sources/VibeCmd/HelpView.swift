import SwiftUI

struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Справка VibeCmd") { openWindow(id: "help") }
                .keyboardShortcut("?", modifiers: .command)
        }
        CommandGroup(replacing: .appInfo) {
            Button("О программе VibeCmd") {
                NSApp.orderFrontStandardAboutPanel(options: [
                    .credits: NSAttributedString(string: "Двухпанельный файловый менеджер для macOS\nАрхивы: системная библиотека libarchive")
                ])
            }
        }
    }
}

struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
                    VStack(alignment: .leading) {
                        Text("VibeCmd").font(.largeTitle.bold())
                        Text("Краткое руководство").foregroundStyle(.secondary)
                    }
                }
                Text("Цветная полоса отмечает активную панель. Кнопка справа вверху показывает одну панель или обе. В однопанельном режиме щёлкните по шапке с путём другой панели, чтобы переключиться на неё. F5 позволяет выбрать папку назначения в любом режиме.")
                GroupBox {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                        shortcut("Tab", "Переключить панель (когда открыты две)")
                        shortcut("Enter / двойной клик", "Открыть файл, папку или архив")
                        shortcut("⌘↑  /  ⇧⌘G", "На уровень выше / перейти по пути")
                        shortcut("⌘A  /  Shift + стрелки", "Выделить всё / изменить диапазон")
                        shortcut("Esc", "Снять выделение в активной панели")
                        shortcut("⌘C  /  ⌘X  /  ⌘V", "Копировать / вырезать / вставить файлы")
                        shortcut("⌘Z", "Отменить копирование, перемещение или удаление файлов")
                        shortcut("⌘⇧Z", "Повторить отменённую файловую операцию")
                        shortcut("F2  /  F3  /  F4", "Переименовать / просмотр / редактор")
                        shortcut("F5", "Копировать с выбором папки")
                        shortcut("F6", "Переместить в папку другой панели (когда открыты две)")
                        shortcut("F7  /  F8 или Delete", "Новая папка / в Корзину")
                        shortcut("Backspace", "Назад без выделения / в Корзину с выделением")
                        shortcut("⌘⌫", "Переместить выделенное в Корзину без подтверждения")
                        shortcut("⌘I  /  ⇧⌘K", "Свойства / создать архив")
                        shortcut("⌘R  /  ⇧⌘.", "Обновить / показать скрытые файлы")
                        shortcut("⌘+  /  ⌘−", "Увеличить / уменьшить миниатюры")
                        shortcut("⌘K  /  ⌘,", "Подключить SMB / настройки")
                    }.padding(8)
                } label: { Label("Клавиши", systemImage: "keyboard") }
                topic("Выделение", "Потяните мышью для выделения рамкой. ⌘-клик переключает отдельные файлы, Shift-клик выделяет диапазон. Клик по пустому месту снимает выделение.")
                topic("Архивы", "Двойной клик открывает архив для просмотра. Чтобы извлечь файлы, нажмите правой кнопкой на архив и выберите «Распаковать…». Для создания архива выберите «Сжать…» на файлах или папках. Создание RAR требует утилиты rar.")
                topic("Сеть и доступ", "Введите адрес smb://сервер/ресурс и выберите подключённый том в меню дисков. Разрешения на папки проверьте в меню VibeCmd → Доступ к файлам и папкам…")
                topic("iPhone, iPad и Android", "Подключите и разблокируйте устройство. На Android выберите «Передача файлов» по USB, на iPhone или iPad подтвердите доверие к Mac. Откройте меню дисков → Фото и видео с USB-устройства… F5 копирует выбранное на Mac, а Esc снимает выделение и скрывает миниатюру.")
                SettingsLink { Label("Настроить вид панелей", systemImage: "gearshape") }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 480, minHeight: 360)
    }

    private func shortcut(_ keys: String, _ action: String) -> some View {
        GridRow {
            Text(keys).fontWeight(.medium).foregroundStyle(Color.accentColor)
            Text(action)
        }
    }

    private func topic(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(text).foregroundStyle(.secondary)
        }
    }
}
