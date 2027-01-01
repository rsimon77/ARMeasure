import AppKit
import SwiftUI

/// Egér és billentyűzet a rajz fölött; minden eseményt a modell műveleteire fordít.
struct ContourEvents: NSViewRepresentable {
    let model: ContourModel
    func makeNSView(context: Context) -> ContourEventView { ContourEventView(model: model) }
    func updateNSView(_ view: ContourEventView, context: Context) { view.model = model }
}

final class ContourEventView: NSView {
    var model: ContourModel
    private var last = CGPoint.zero

    init(model: ContourModel) {
        self.model = model
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// A VoiceOver a rajz elemeit olvassa.
    override func isAccessibilityElement() -> Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func location(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        last = location(e)
        // ⌃-kattintás is helyi menü.
        if e.modifierFlags.contains(.control) { if let m = menu(for: e) { NSMenu.popUpContextMenu(m, with: e, for: self) }; return }
        model.pressed(last, clicks: e.clickCount)
    }
    override func mouseDragged(with e: NSEvent) {
        last = location(e)
        model.dragged(last, free: e.modifierFlags.contains(.option))
        if model.spaceDown { NSCursor.closedHand.set() }
    }
    override func mouseUp(with e: NSEvent) { model.released(); updateCursor() }
    override func mouseMoved(with e: NSEvent) { last = location(e); model.cursor = last; updateCursor() }
    override func mouseExited(with e: NSEvent) { model.cursor = nil; NSCursor.arrow.set() }
    override func flagsChanged(with e: NSEvent) {
        if model.isDragging { model.dragged(last, free: e.modifierFlags.contains(.option)) }
    }

    private func updateCursor() {
        if model.spaceDown { NSCursor.openHand.set(); return }
        switch model.hit(last) {
        case .corner, .resize: NSCursor.crosshair.set()
        case .wall, .openingEnd: NSCursor.resizeLeftRight.set()
        case .opening, .furniture: NSCursor.openHand.set()
        case .rotate, .suggestion: NSCursor.pointingHand.set()
        case .empty: NSCursor.arrow.set()
        }
    }

    override func scrollWheel(with e: NSEvent) {
        let precise = e.hasPreciseScrollingDeltas
        if e.modifierFlags.contains(.command) {
            model.magnify(by: exp(e.scrollingDeltaY * (precise ? 0.008 : 0.12)), around: location(e))
        } else {
            let k = precise ? 1.0 : 12
            model.scroll(by: CGSize(width: e.scrollingDeltaX * k, height: e.scrollingDeltaY * k))
        }
    }
    override func magnify(with e: NSEvent) { model.magnify(by: 1 + e.magnification, around: location(e)) }

    /// ⌘0 a menüben az alaprajzé; a kontúron itt kezeljük.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, e.charactersIgnoringModifiers == "0" else {
            return super.performKeyEquivalent(with: e)
        }
        model.fit()
        return true
    }

    override func keyDown(with e: NSEvent) {
        let flags = e.modifierFlags
        guard !flags.contains(.command), !flags.contains(.control) else { super.keyDown(with: e); return }
        let step = flags.contains(.option) ? 0.001 : flags.contains(.shift) ? 0.1 : 0.01
        switch e.keyCode {
        case 123: model.nudge(-1, 0, step: step)
        case 124: model.nudge(1, 0, step: step)
        case 125: model.nudge(0, 1, step: step)
        case 126: model.nudge(0, -1, step: step)
        case 51, 117: model.delete()
        case 53: model.cancel()
        case 49: model.spaceDown = true; NSCursor.openHand.set()
        default: super.keyDown(with: e)
        }
    }
    override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 { model.spaceDown = false; NSCursor.arrow.set() } else { super.keyUp(with: e) }
    }
    override func resignFirstResponder() -> Bool { model.spaceDown = false; return true }
    override func cancelOperation(_ sender: Any?) { model.cancel() }
    /// Szerkesztés > Törlés.
    @objc func delete(_ sender: Any?) { model.delete() }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let items = model.menu(at: location(event))
        return items.isEmpty ? nil : Self.menu(items)
    }

    static func menu(_ items: [ContourModel.MenuItem]) -> NSMenu {
        let menu = NSMenu()
        for i in items {
            if i.title == "-" { menu.addItem(.separator()); continue }
            let item = ActionItem(title: i.title, action: i.action)
            if !i.children.isEmpty { item.submenu = Self.menu(i.children) }
            menu.addItem(item)
        }
        return menu
    }

    private final class ActionItem: NSMenuItem {
        private var run: (() -> Void)?
        init(title: String, action: (() -> Void)?) {
            run = action
            super.init(title: title, action: #selector(fire), keyEquivalent: "")
            target = self
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func fire() { run?() }
    }
}
