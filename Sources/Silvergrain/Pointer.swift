import SwiftUI

extension View {
    /// Show what a drag or click does here. `pointerStyle` needs macOS 15.
    /// Pass `dragging` only while the drag lasts. It then also applies outside the view.
    func pointer(_ cursor: NSCursor?, dragging: NSCursor? = nil, round: Bool = false) -> some View {
        modifier(PointerModifier(cursor: cursor, dragging: dragging, round: round))
    }
}

private struct PointerModifier: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    let cursor, dragging: NSCursor?
    let round: Bool

    // An overlay would take the clicks. Behind the content, gestures still work.
    func body(content: Content) -> some View {
        content.background(PointerArea(cursor: enabled ? dragging ?? cursor : nil,
                                       held: enabled && dragging != nil, round: round))
    }
}

private struct PointerArea: NSViewRepresentable {
    let cursor: NSCursor?
    let held, round: Bool

    func makeNSView(context: Context) -> PointerView { PointerView(round: round) }
    func updateNSView(_ view: PointerView, context: Context) { view.show(cursor, held: held) }
}

/// Set the pointer rather than push it, so there is nothing to pop when a view goes away.
final class PointerView: NSView {
    private let round: Bool
    private var cursor: NSCursor?
    private var held = false
    private var shown = false

    init(round: Bool = false) {
        self.round = round
        super.init(frame: .zero)
        clipsToBounds = true // Otherwise visibleRect reaches past the view.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect
        ], owner: self))
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(settle), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { nil }

    private var hovered: Bool {
        guard let window, window.isKeyWindow else { return false }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return visibleRect.contains(point) && (!round || NSBezierPath(ovalIn: bounds).contains(point))
    }

    func show(_ next: NSCursor?, held holding: Bool) {
        guard next !== cursor || holding != held else { return }
        clear()
        cursor = next
        held = holding
        refresh()
    }

    private func refresh() {
        guard let cursor, held || hovered else { return clear() }
        cursor.set()
        shown = true
    }

    // Leave the pointer alone once another view has set its own.
    private func clear() {
        if shown, NSCursor.current === cursor { NSCursor.arrow.set() }
        shown = false
    }

    // A view can appear, or its window can become active, under a still mouse.
    // AppKit sets the arrow after either one, so wait for it to finish.
    @objc private func settle() {
        DispatchQueue.main.async { [weak self] in
            if NSEvent.pressedMouseButtons == 0 { self?.refresh() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        settle()
    }

    override func cursorUpdate(with event: NSEvent) {
        if cursor != nil, held || hovered { refresh() } else { super.cursorUpdate(with: event) }
    }
    override func mouseEntered(with event: NSEvent) { refresh() }
    override func mouseMoved(with event: NSEvent) { refresh() }
    override func mouseExited(with event: NSEvent) { if !held { clear() } }

    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { show(nil, held: false) }
        super.viewWillMove(toWindow: window)
    }
}
