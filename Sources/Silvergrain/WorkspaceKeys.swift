import SwiftUI

// A slider, the canvas and the filmstrip all share the same shortcuts.
// Keep text commands, sheets, popovers and other windows with their own responder.
struct WorkspaceKeys: NSViewRepresentable {
    let handle: @MainActor (NSEvent) -> Bool

    final class KeyView: NSView {
        var monitor: Any?
        var handle: (@MainActor (NSEvent) -> Bool)?
    }

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let view, let window = view.window, window.isKeyWindow, event.window === window,
                  window.attachedSheet == nil, !(window.firstResponder is NSTextView),
                  view.handle?(event) == true else { return event }
            return nil
        }
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
        view.handle = nil
    }
}
