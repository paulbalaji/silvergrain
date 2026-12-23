import SwiftUI

// A slider, the canvas and the filmstrip all share the same shortcuts.
// Keep text commands, sheets, popovers and other windows with their own responder.
struct WorkspaceKeys: NSViewRepresentable {
    let presenting: Bool
    let handle: @MainActor (NSEvent) -> Bool

    final class KeyView: NSView {
        var presenting = false
        var monitor: Any?
        var handle: (@MainActor (NSEvent) -> Bool)?
    }

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let view, let window = view.window, window.isKeyWindow, event.window === window,
                  window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
            if let editor = window.firstResponder as? NSTextView {
                guard view.presenting, event.keyCode == 53, !editor.hasMarkedText() else { return event }
            }
            return view.handle?(event) == true ? nil : event
        }
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.presenting = presenting
        view.handle = handle
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
        view.handle = nil
    }
}
