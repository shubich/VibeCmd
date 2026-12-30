import SwiftUI

// Capture modifiers at mouse-down and select before AppKit starts tracking the menu.
struct FilePointer: NSViewRepresentable {
    let select: (NSEvent.ModifierFlags) -> Void
    let open: () -> Void
    let context: () -> NSMenu
    let drag: (Int, Int) -> Void
    let grid: Bool

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.pointer = self
        view.enabled = context.environment.isEnabled
    }

    final class Surface: NSView {
        var pointer: FilePointer?
        var enabled = true
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard enabled else { return }
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
            if event.clickCount == 2 && event.modifierFlags.intersection([.command, .shift]).isEmpty {
                pointer?.open()
            } else {
                pointer?.select(event.modifierFlags)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard enabled, let pointer else { return }
            let point = convert(event.locationInWindow, from: nil)
            let column = pointer.grid ? Int(floor(point.x / (bounds.width + 6))) : 0
            let row = Int(floor(point.y / (bounds.height + (pointer.grid ? 6 : 1))))
            pointer.drag(column, row)
        }

        override func rightMouseDown(with event: NSEvent) {
            guard enabled, let menu = pointer?.context() else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }
}

final class FileMenuItem: NSMenuItem {
    private var handler: () -> Void = {}

    init(_ title: String, handler: @escaping () -> Void) {
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.handler = handler
        target = self
    }

    required init(coder: NSCoder) { super.init(coder: coder) }
    @objc private func invoke() { handler() }
}
