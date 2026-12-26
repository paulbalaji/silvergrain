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
    // Neighbouring sliders share one cursor, so remember which view set it.
    private static weak var owner: PointerView?
    private let round: Bool
    private var cursor: NSCursor?
    private var held = false

    init(round: Bool = false) {
        self.round = round
        super.init(frame: .zero)
        clipsToBounds = true // Otherwise visibleRect reaches past the view.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect
        ], owner: self))
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(settle), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(clear), name: NSWindow.didResignKeyNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var wanted: Bool {
        guard let window, window.isKeyWindow else { return false }
        if held { return true }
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
        guard let cursor, wanted else { return clear() }
        // A drag keeps its pointer while it crosses other views.
        if let owner = Self.owner, owner !== self, owner.held { return }
        cursor.set()
        Self.owner = self
    }

    @objc private func clear() {
        guard Self.owner === self else { return }
        Self.owner = nil
        // A text field may already have set its own.
        if NSCursor.current === cursor { NSCursor.arrow.set() }
    }

    // A view can appear, or its window can become active, under a still mouse.
    // AppKit sets the arrow after either one, so wait for it to finish.
    @objc private func settle() {
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        settle()
    }

    override func cursorUpdate(with event: NSEvent) {
        if cursor != nil, wanted { refresh() } else { super.cursorUpdate(with: event) }
    }
    override func mouseEntered(with event: NSEvent) { refresh() }
    override func mouseMoved(with event: NSEvent) { refresh() }
    override func mouseExited(with event: NSEvent) { if !held { clear() } }

    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { show(nil, held: false) }
        super.viewWillMove(toWindow: window)
    }
}
