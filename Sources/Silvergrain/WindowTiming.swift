#if TIMING
import AppKit
import Grain

/// Hooks for WindowBench. The app is built without the TIMING flag, so none of this ships.
/// Views report what they show and how long they waited for it. No hook knows which renderer ran.
@MainActor package enum WindowTiming {
    package enum Area: Sendable { case canvas, histogram, thumbnail }

    /// Pixels or a plot that a view has just put into the window for the first time.
    package struct Update {
        package let area: Area
        package let photo: String
        /// The newest input this picture answers.
        package let input: Double
        /// When the view first asked for it. Nil when it was already in memory.
        package let requested: Double?
        /// False while a smaller placeholder stands in for the full preview.
        package let complete: Bool
    }

    /// Set to the event timestamp as each input is dispatched.
    package static var input = 0.0
    package static var sliders = [String: CGRect]()
    package static var shown: (Update) -> Void = { _ in }
    /// Every wait for a renderer, and whether its result was used.
    package static var waited: (Area, _ start: Double, _ end: Double, _ used: Bool) -> Void = { _, _, _, _ in }

    private static var answers = [ObjectIdentifier: (input: Double, requested: Double)]()
    private static var canvas: (image: CGImage, photo: String, complete: Bool)?
    private static var plot: (input: Double, requested: Double, photo: String)?

    package static func forgetCanvas() { canvas = nil }

    static func area(_ edge: Int) -> Area? { edge == 2048 ? .canvas : edge == 640 ? .thumbnail : nil }

    static func rendered(_ image: CGImage, edge: Int, input: Double, requested: Double) {
        if area(edge) != nil { answers[ObjectIdentifier(image)] = (input, requested) }
    }

    /// Called while SwiftUI evaluates the view that is about to draw `image`.
    static func frame(_ image: CGImage?, edge: Int, photo: String, current: Bool, complete: Bool, input: Double) {
        guard let image, let area = area(edge) else { return }
        let answer = answers[ObjectIdentifier(image)]
        if area == .thumbnail {
            guard let answer else { return }
            answers[ObjectIdentifier(image)] = nil
            shown(Update(area: area, photo: photo, input: answer.input, requested: answer.requested, complete: true))
            return
        }
        if let canvas, canvas.image === image, canvas.photo == photo, canvas.complete == complete { return }
        canvas = (image, photo, complete)
        // A retained frame answers the older input it was rendered for, not the current one.
        shown(Update(area: area, photo: photo, input: current ? input : answer?.input ?? input,
                     requested: answer?.requested, complete: complete))
    }

    static func plotted(photo: String, input: Double, requested: Double) { plot = (input, requested, photo) }

    /// Called while the histogram draws.
    static func drewHistogram() {
        guard let plot else { return }
        self.plot = nil
        shown(Update(area: .histogram, photo: plot.photo, input: plot.input, requested: plot.requested, complete: true))
    }
}
#endif
