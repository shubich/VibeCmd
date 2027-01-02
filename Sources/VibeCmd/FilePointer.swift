import SwiftUI
import Carbon.HIToolbox
import Files

struct FileBounds: PreferenceKey {
    static let defaultValue: [URL: Anchor<CGRect>] = [:]

    static func reduce(value: inout [URL: Anchor<CGRect>], nextValue: () -> [URL: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct FileFrames {
    let frames: [URL: CGRect]

    func item(at point: CGPoint) -> URL? {
        frames.first { $0.value.contains(point) }?.key
    }

    func intersecting(_ rect: CGRect) -> Set<URL> {
        Set(frames.compactMap { id, frame in frame.intersects(rect) ? id : nil })
    }
}

struct FilePointer: NSViewRepresentable {
    let layout: FileFrames
    let model: Pane
    let activate: () -> Void
    let isListFocused: () -> Bool
    let trashSelection: () -> Void
    let trashImmediately: () -> Void
    let clipboard: (ClipboardAction) -> Void
    let open: (Entry) -> Void
    let menu: (Entry?) -> NSMenu?

    func makeNSView(context: Context) -> Surface { Surface() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.pointer = self
        view.enabled = context.environment.isEnabled
    }

    enum ClipboardAction: String {
        case copy = "c", cut = "x", paste = "v"

        init?(_ event: NSEvent) {
            guard let action = Self(rawValue: event.characters?.lowercased() ?? "") ??
                Self(rawValue: event.charactersIgnoringModifiers?.lowercased() ?? "") else { return nil }
            self = action
        }
    }

    enum BackspaceAction {
        case previous, confirmTrash, trashImmediately

        init?(modifiers: NSEvent.ModifierFlags, hasSelection: Bool, readOnly: Bool) {
            if modifiers.isEmpty && !hasSelection {
                self = .previous
            } else if hasSelection && !readOnly && modifiers.isEmpty {
                self = .confirmTrash
            } else if hasSelection && !readOnly && modifiers == .command {
                self = .trashImmediately
            } else {
                return nil
            }
        }
    }

    final class Surface: NSView, NSViewToolTipOwner {
        var pointer: FilePointer? {
            didSet {
                guard oldValue?.layout.frames != pointer?.layout.frames else { return }
                // This overlay receives hover events before the SwiftUI cells do.
                removeAllToolTips()
                tooltipItems.removeAll(keepingCapacity: true)
                if let frames = pointer?.layout.frames {
                    for (id, frame) in frames where !frame.isEmpty {
                        tooltipItems[addToolTip(frame, owner: self, userData: nil)] = id
                    }
                }
            }
        }
        var enabled = true
        private var tooltipItems: [NSView.ToolTipTag: URL] = [:]
        private var origin: CGPoint?
        private var baseline = Set<URL>()
        private var keyMonitor: Any?
        private let marquee: NSView = {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.borderWidth = 1
            box.layer?.borderColor = NSColor.controlAccentColor.cgColor
            box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
            return box
        }()

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                  userData data: UnsafeMutableRawPointer?) -> String {
            guard enabled, let id = tooltipItems[tag] else { return "" }
            return pointer?.model.entry(for: id)?.name ?? id.lastPathComponent
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            guard window != nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.enabled, let pointer = self.pointer, pointer.isListFocused(),
                      !(window.firstResponder is NSTextView)
                else { return event }

                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                if event.keyCode == kVK_Escape, modifiers.isEmpty, window.attachedSheet == nil,
                   !pointer.model.selection.isEmpty {
                    pointer.model.replaceSelection([])
                    return nil
                }
                if modifiers == .command, window.attachedSheet == nil, let action = ClipboardAction(event) {
                    if !event.isARepeat { pointer.clipboard(action) }
                    return nil
                }
                if modifiers == .command,
                   event.characters?.lowercased() == "a" || event.charactersIgnoringModifiers?.lowercased() == "a" {
                    pointer.model.selectAllVisible()
                    return nil
                }
                if event.keyCode == kVK_Delete, window.attachedSheet == nil,
                   let action = BackspaceAction(modifiers: modifiers, hasSelection: !pointer.model.selection.isEmpty,
                                                readOnly: pointer.model.readOnly) {
                    if !event.isARepeat {
                        switch action {
                        case .previous: pointer.model.navigate(.previous)
                        case .confirmTrash: pointer.trashSelection()
                        case .trashImmediately: pointer.trashImmediately()
                        }
                    }
                    return nil
                }
                return event
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard enabled, let pointer else { return }
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
            pointer.activate()
            let point = convert(event.locationInWindow, from: nil)
            origin = point
            let flags = event.modifierFlags
            baseline = flags.contains(.command) ? pointer.model.selection : []
            guard let id = pointer.layout.item(at: point) else {
                pointer.model.replaceSelection([])
                return
            }
            pointer.model.select(id, extending: flags.contains(.shift), toggling: flags.contains(.command))
            if event.clickCount == 2 && flags.intersection([.command, .shift]).isEmpty,
               let entry = pointer.model.entry(for: id) {
                origin = nil
                pointer.open(entry)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard enabled, let pointer, let origin else { return }
            let point = convert(event.locationInWindow, from: nil)
            let dx = abs(point.x - origin.x), dy = abs(point.y - origin.y)
            guard marquee.superview != nil || max(dx, dy) >= 3 else { return }
            let rect = CGRect(x: min(point.x, origin.x), y: min(point.y, origin.y),
                              width: max(1, dx), height: max(1, dy))
            if marquee.superview == nil { addSubview(marquee) }
            marquee.frame = rect.intersection(bounds)
            pointer.model.replaceSelection(baseline.union(pointer.layout.intersecting(rect)))
        }

        override func mouseUp(with event: NSEvent) {
            origin = nil
            baseline.removeAll()
            marquee.removeFromSuperview()
        }

        override func rightMouseDown(with event: NSEvent) {
            guard enabled, let pointer else { return }
            let point = convert(event.locationInWindow, from: nil)
            let entry = pointer.layout.item(at: point).flatMap { pointer.model.entry(for: $0) }
            if let menu = pointer.menu(entry) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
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
