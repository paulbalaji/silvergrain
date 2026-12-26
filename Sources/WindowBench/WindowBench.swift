import AppKit
import Grain
import Metal
import os
import QuartzCore
import Silvergrain

// Measure the real app window from input to the frame that shows the result.
// The parent makes a disposable catalogue. A child process runs the app on it
// with its own home folder, so preferences, presets and catalogues stay untouched.
private let deadline = 60.0
private let stripPhotos = 260

@main @MainActor enum WindowBench {
    static func main() async {
        do {
            if let root = ProcessInfo.processInfo.environment["SILVERGRAIN_TIMING_ROOT"] {
                try measure(URL(fileURLWithPath: root))
            } else {
                try await prepare(CommandLine.arguments.dropFirst().first ?? "", CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath: $0) })
            }
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func prepare(_ part: String, _ files: [URL]) async throws {
        guard ["browse", "edit", "panels"].contains(part), files.count >= 4 else { throw Failure("Usage: timing -- browse|edit|panels PHOTO PHOTO PHOTO PHOTO [...]") }
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: "silvergrain-timing-" + UUID().uuidString)
        let home = root.appending(path: "home"), originals = root.appending(path: "originals")
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
        try manager.createDirectory(at: originals, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let catalogue = try Catalogue(at: root.appending(path: "catalogue"))
        let engine = Imaging(previews: catalogue.previews)
        var photos = [Photo]()
        for file in files {
            let copy = originals.appending(path: file.lastPathComponent)
            try manager.copyItem(at: file, to: copy)
            photos.append(try await engine.ingest(copy))
        }
        // Fill the grid and filmstrip. Different edits stop these copies sharing a finished thumbnail.
        let masters = photos
        for index in 0..<max(0, stripPhotos - masters.count) {
            var copy = masters[index % masters.count]
            copy.virtualCopy = "timing-\(index)"
            copy.edits.exposure = Double(index + 1) / 500
            photos.append(copy)
        }
        try catalogue.save(photos)

        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.environment = ProcessInfo.processInfo.environment.merging([
            "SILVERGRAIN_TIMING_ROOT": root.path, "SILVERGRAIN_TIMING_PART": part,
            "SILVERGRAIN_HOME": root.appending(path: "catalogue").path,
            "HOME": home.path, "CFFIXED_USER_HOME": home.path
        ]) { $1 }
        try child.run()
        // The child stops itself at the deadline. This covers a hang.
        for _ in 0..<Int(deadline + 5) * 10 where child.isRunning { usleep(100_000) }
        if child.isRunning { child.terminate() }
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw Failure("The timed app stopped early.") }
    }

    private static func measure(_ root: URL) throws {
        // Without this isolation the app would open the user's own catalogue.
        guard root.lastPathComponent.hasPrefix("silvergrain-timing-"),
              ProcessInfo.processInfo.environment["SILVERGRAIN_HOME"] == root.appending(path: "catalogue").path,
              URL.applicationSupportDirectory.path.hasPrefix(root.path) else { throw Failure("The timed app is not isolated.") }
        let paths = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        for case let file as URL in paths ?? .init() { evict(file) }
        let bench = Recorder()
        func stop(_ reason: String) -> Never {
            FileHandle.standardError.write(Data("\(reason) \(bench.state)\n".utf8))
            try? bench.writeRaw()
            exit(1)
        }
        Task {
            do {
                try await bench.run(ProcessInfo.processInfo.environment["SILVERGRAIN_TIMING_PART"] ?? "",
                                    masters: FileManager.default.contentsOfDirectory(atPath: root.path + "/originals").count)
            }
            catch { stop(error.localizedDescription) }
            exit(0)
        }
        Task {
            try? await Task.sleep(for: .seconds(deadline))
            stop("Out of time.")
        }
        runMacHost()
    }

    /// Drop a file from the system's page cache, so its next read comes from the disk.
    private static func evict(_ file: URL) {
        let handle = open(file.path, O_RDONLY)
        guard handle >= 0 else { return }
        defer { close(handle) }
        let size = Int(lseek(handle, 0, SEEK_END))
        guard size > 0, let map = mmap(nil, size, PROT_READ, MAP_SHARED, handle, 0), map != MAP_FAILED else { return }
        msync(map, size, MS_INVALIDATE)
        munmap(map, size)
    }
}

/// Real input reaches the main run loop through a Mach port, so it commits a frame between inputs.
/// Blocks on the main queue and posted events do not let it.
private final class Inbox: NSObject, NSMachPortDelegate, @unchecked Sendable {
    let port = NSMachPort()
    let newest = OSAllocatedUnfairLock<(index: Int, time: Double, merged: Int)?>(initialState: nil)
    var handle: @MainActor () -> Void = {}

    override init() {
        super.init()
        port.setDelegate(self)
    }

    func handle(_ message: PortMessage) { MainActor.assumeIsolated(handle) }
}

@MainActor private final class Recorder {
    private struct Frame: Codable {
        let area: String, photo: String, input: Double, requested: Double?, complete: Bool
        var committed = 0.0, presented = 0.0
    }
    private struct Wait: Codable { let area: String, start: Double, end: Double, used: Bool }
    /// One turn of the main run loop, from waking to sleeping again.
    private struct Pass: Codable { let start: Double, end: Double }
    private struct Raw: Codable {
        let stages: [Stage], frames: [Frame], waits: [Wait], passes: [Pass], refresh: Double
    }
    private var frames = [Frame]()
    private var waits = [Wait]()
    private var passes = [Pass]()
    private var markers = [Double]()
    private var committed = 0
    private var turn = 0, skipped = 0
    private var woke = 0.0
    private var window: NSWindow!
    // A layer has three drawables and the screen can be three refreshes behind. Take turns, so none ever waits.
    private let layers = (0..<4).map { _ in CAMetalLayer() }
    // Not in the public headers. Only this tool uses it, never the app.
    private let commitHandler = NSSelectorFromString("addCommitHandler:forPhase:")
    private lazy var afterCommit = unsafeBitCast(CATransaction.method(for: commitHandler),
        to: (@convention(c) (AnyClass, Selector, @escaping @convention(block) () -> Void, Int32) -> Bool).self)
    private let marker = NSView(frame: CGRect(x: 0, y: 0, width: 4, height: 1))
    private var refresh = 0.0

    // MARK: Observing the window

    private func attach() async throws {
        for _ in 0..<200 {
            window = NSApp.windows.first { $0.title == "Silvergrain" && $0.isVisible }
            if window != nil { break }
            await pause(0.05)
        }
        guard let window, let frame = window.contentView?.superview, let device = MTLCreateSystemDefaultDevice() else { throw Failure("No app window or GPU.") }
        guard CATransaction.responds(to: commitHandler) else { throw Failure("This macOS does not report commits.") }
        // Keep other windows from covering it. A hidden window presents nothing.
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.makeKeyAndOrderFront(nil)
        refresh = 1 / Double(window.screen?.maximumFramesPerSecond ?? 60)

        // Transparent pixels in the same window. Core Animation shows each together with the
        // views' changes and Metal reports when that frame reached the screen.
        marker.wantsLayer = true
        for (index, layer) in layers.enumerated() {
            layer.device = device
            layer.isOpaque = false
            layer.drawableSize = CGSize(width: 1, height: 1)
            layer.presentsWithTransaction = true
            layer.frame = CGRect(x: index, y: 0, width: 1, height: 1)
            marker.layer?.addSublayer(layer)
        }
        // Metal reports no display time for a layer inside SwiftUI's own hosting view.
        frame.addSubview(marker)

        WindowTiming.shown = { [unowned self] in
            add(String(describing: $0.area), photo: $0.photo, input: $0.input, requested: $0.requested, complete: $0.complete)
        }
        WindowTiming.waited = { [unowned self] in waits.append(Wait(area: String(describing: $0), start: $1, end: $2, used: $3)) }
        observe(.afterWaiting, order: .min) { [unowned self] in woke = CACurrentMediaTime() }
        observe(.beforeWaiting, order: .max) { [unowned self] in passes.append(Pass(start: woke, end: CACurrentMediaTime())) }
        // A layer's first drawable, and its first after about a second of rest, has no display time. Keep them all going.
        let pulse = Timer(timeInterval: 0.1, repeats: true) { [unowned self] _ in MainActor.assumeIsolated { present { _ in } } }
        RunLoop.main.add(pulse, forMode: .common)
        try await focus()
        // Leave the search field, or it swallows the shortcuts.
        window.makeFirstResponder(nil)
    }

    /// Shortcuts need the keyboard focus, and AppKit swallows the first click on a window without it.
    private func focus() async throws {
        for _ in 0..<100 where !window.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            await pause(0.02)
        }
        guard window.isKeyWindow else { throw Failure("Another app keeps the keyboard focus.") }
    }

    private func observe(_ activity: CFRunLoopActivity, order: CFIndex, _ body: @escaping @MainActor () -> Void) {
        CFRunLoopAddObserver(CFRunLoopGetMain(), CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { _, _ in
            MainActor.assumeIsolated(body)
        }, .commonModes)
    }

    private func add(_ area: String, photo: String = "", input: Double, requested: Double? = nil, complete: Bool = true) {
        frames.append(Frame(area: area, photo: photo, input: input, requested: requested, complete: complete))
        guard frames.count == committed + 1 else { return }
        mark(from: committed)
        // AppKit can commit part way through a pass or in the next one, so ask Core Animation. Phase 2 is after the commit.
        let block: @convention(block) () -> Void = { [unowned self] in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                for index in committed..<frames.count { frames[index].committed = now }
                committed = frames.count
            }
        }
        _ = afterCommit(CATransaction.self, commitHandler, block, 2)
    }

    /// Put one marker into the transaction that is about to carry these updates to the screen.
    private func mark(from start: Int, to end: Int? = nil, tries: Int = 60) {
        let time = CACurrentMediaTime()
        present { [unowned self] shown in
            // Everything else that was committed together.
            let end = end ?? frames[start...].firstIndex { $0.committed != frames[start].committed } ?? frames.count
            // Now and then the screen skips a marker. The next one gives a later time, never an earlier one.
            if shown == 0, tries > 1 {
                skipped += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + refresh) { MainActor.assumeIsolated { self.mark(from: start, to: end, tries: tries - 1) } }
                return
            }
            for index in start..<end { frames[index].presented = shown }
        }
        markers.append(CACurrentMediaTime() - time)
    }

    /// Ask Metal when the current transaction reaches the screen.
    private func present(_ shown: @escaping @MainActor (Double) -> Void) {
        turn += 1
        guard let drawable = layers[turn % layers.count].nextDrawable() else { return }
        drawable.addPresentedHandler { drawable in
            let time = drawable.presentedTime
            DispatchQueue.main.async { MainActor.assumeIsolated { shown(time) } }
        }
        // Nothing is drawn. Only its place in the transaction matters.
        drawable.present()
    }

    // MARK: Driving the window

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func key(_ text: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> Double {
        let time = CACurrentMediaTime()
        WindowTiming.input = time
        NSApp.postEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time,
                                         windowNumber: window.windowNumber, context: nil, characters: text,
                                         charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!, atStart: false)
        return time
    }

    private func arrow(_ step: Int) -> Double {
        key(step > 0 ? "\u{F703}" : "\u{F702}", code: step > 0 ? 124 : 123, flags: [.function, .numericPad])
    }

    /// Make one input per display refresh. Another thread keeps time, so a busy main thread cannot slow the input.
    /// It then gets the newest input and how many were merged into it, as AppKit does with real drags.
    private func stream(_ count: Int, _ send: @escaping @MainActor (_ index: Int, _ time: Double, _ merged: Int) -> Void) async -> [Double] {
        let interval = refresh, inbox = Inbox()
        inbox.handle = {
            guard let input = inbox.newest.withLock({ held in defer { held = nil }; return held }) else { return }
            send(input.index, input.time, input.merged)
        }
        RunLoop.main.add(inbox.port, forMode: .common)
        defer { RunLoop.main.remove(inbox.port, forMode: .common) }
        return await withCheckedContinuation { done in
            Thread.detachNewThread {
                var times = [Double]()
                let start = CACurrentMediaTime()
                for index in 0..<count {
                    Thread.sleep(until: Date(timeIntervalSinceNow: start + Double(index) * interval - CACurrentMediaTime()))
                    let time = CACurrentMediaTime()
                    times.append(time)
                    let idle = inbox.newest.withLock { held in
                        defer { held = (index, time, (held?.merged ?? 0) + 1) }
                        return held == nil
                    }
                    if idle { inbox.port.send(before: Date(timeIntervalSinceNow: 1), components: nil, from: nil, reserved: 0) }
                }
                // Let the last one through before the port goes away.
                Thread.sleep(forTimeInterval: 0.3)
                done.resume(returning: times)
            }
        }
    }

    private func drag(_ slider: String) async throws -> [Double] {
        guard let rail = WindowTiming.sliders[slider], let content = window.contentView else { throw Failure("No \(slider) slider.") }
        let count = Int(1.5 / refresh), reach = min(45, rail.width * 0.4), number = window.windowNumber
        let centre = content.convert(CGPoint(x: rail.midX, y: content.isFlipped ? rail.midY : content.bounds.height - rail.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, _ x: Double, _ time: Double) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: centre.x + x, y: centre.y), modifierFlags: [], timestamp: time,
                               windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard content.bounds.contains(content.convert(centre, from: nil)) else { throw Failure("The \(slider) slider is off screen.") }
        try await focus()
        let before = waits.count
        if let down = mouse(.leftMouseDown, 0, CACurrentMediaTime()) { NSApp.postEvent(down, atStart: false) }
        await pause(0.1)
        // Right, then left past the centre, then part of the way back. Every event changes the value, and
        // the last one differs from the first, so there is always a new frame to wait for.
        let times = await stream(count) { index, time, _ in
            let turn = Double(index + 1) / Double(count) * 3.5
            if let event = mouse(.leftMouseDragged, reach * (turn < 1 ? turn : turn < 3 ? 2 - turn : turn - 4), time) {
                WindowTiming.input = time
                NSApp.sendEvent(event)
            }
        }
        if let last = times.last { await arrival("canvas", after: last); await arrival("histogram", after: last) }
        guard waits.dropFirst(before).contains(where: { $0.area == "canvas" }) else { throw Failure("The \(slider) slider did not move.") }
        if let up = mouse(.leftMouseUp, 0, CACurrentMediaTime()) { NSApp.postEvent(up, atStart: false) }
        await pause(0.5)
        return times
    }

    private func scroll(_ area: String, horizontal: Bool, forwards: Bool) async throws -> [Double] {
        func views(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(views) }
        let found = views(window.contentView!).filter { (($0.documentView?.frame.width ?? 0) > $0.frame.width + 1) == horizontal }
        guard let view = found.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            throw Failure("Nothing to scroll in the \(area).")
        }
        let watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: view.contentView, queue: nil) { [unowned self] _ in
            MainActor.assumeIsolated { add(area, input: WindowTiming.input) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let step: Int32 = forwards ? -20 : 20
        let times = await stream(Int(1.5 / refresh)) { _, time, merged in
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: horizontal ? 0 : step * Int32(merged),
                                      wheel2: horizontal ? step * Int32(merged) : 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) else { return }
            // A scroll event made here belongs to no window, so hand it to the view under it.
            WindowTiming.input = time
            view.scrollWheel(with: event)
        }
        await pause(0.7)
        return times
    }

    /// Wait for the frame that answers `time`. The pause between looks does not affect its timestamps.
    @discardableResult private func arrival(_ area: String, after time: Double, limit: Double = 3) async -> Bool {
        for _ in 0..<Int(limit / 0.01) {
            if frames.contains(where: { $0.area == area && $0.input >= time && $0.complete && $0.presented > 0 }) { return true }
            await pause(0.01)
        }
        return false
    }

    // MARK: The run

    func run(_ part: String, masters: Int) async throws {
        try await attach()
        await pause(1.5)
        // Wait until the window really is on screen.
        for tries in 0... {
            let count = frames.count
            for _ in 0..<4 { add("start", input: 0); await pause(0.05) }
            await pause(0.1)
            if frames[count...].allSatisfy({ $0.presented > 0 }) { break }
            if tries == 10 { throw Failure("The window is not on screen.") }
        }
        var idle = [Double]()
        for _ in 0..<20 {
            await pause(0.05)
            idle.append(CACurrentMediaTime())
            add("idle", input: idle.last!)
        }
        record("Unchanged window", "idle", idle, stream: false)

        switch part {
        case "edit": try await edit()
        case "panels": try await panels()
        default: try await browse(masters)
        }
        await pause(0.3)
        try report()
    }

    private func browse(_ masters: Int) async throws {
        try await scrolls("grid", "Library grid")
        for pass in ["cold", "warm"] {
            var times = [Double]()
            for index in 0..<masters {
                times.append(try await open { key("d", code: 2) })
                _ = key("g", code: 5)
                await pause(0.2)
                if index < masters - 1 { _ = arrow(1); await pause(0.3) }
            }
            record("Open in Develop, first picture, " + pass, "canvas", times, stream: false, partial: true)
            record("Open in Develop, full preview, " + pass, "canvas", times, stream: false)
            for _ in 1..<masters { _ = arrow(-1); await pause(0.05) }
            await pause(0.3)
        }
        _ = try await open { key("d", code: 2) }
        var times = [Double]()
        for _ in 1..<masters { times.append(try await open { arrow(1) }) }
        record("Next photo in Develop, full preview, warm", "canvas", times, stream: false)
        try await scrolls("filmstrip", "Filmstrip")
    }

    private func edit() async throws {
        _ = try await open { key("d", code: 2) }
        for photo in 0..<4 {
            if photo > 0 { _ = try await open { arrow(1) } }
            for pass in ["first", "repeat"] {
                for slider in ["Exposure", "Contrast"] {
                    let times = try await drag(slider)
                    record("\(slider) drag, " + pass, "canvas", times)
                    record("Histogram after the last input of a drag", "histogram", times.suffix(1), stream: false)
                }
            }
        }
    }

    /// The same drag with parts of the window hidden. The difference is what those parts cost.
    private func panels() async throws {
        let strip = { [self] in key("\u{F709}", code: 97, flags: .function) }, left = { [self] in key("\u{F70A}", code: 98, flags: .function) }
        _ = try await open { key("d", code: 2) }
        for photo in 0..<3 {
            if photo > 0 { _ = try await open { arrow(1) } }
            for (title, toggle) in [("all panels", nil), ("no filmstrip", strip), ("no filmstrip or left panel", left), ("no left panel", strip)] {
                if let toggle { try await focus(); _ = toggle(); await pause(0.5) }
                record("Contrast drag, " + title, "canvas", try await drag("Contrast"))
            }
            try await focus()
            _ = left()
            await pause(0.5)
        }
    }

    /// Send the key, then wait for the full preview.
    private func open(_ send: () -> Double) async throws -> Double {
        try await focus()
        WindowTiming.forgetCanvas()
        let time = send()
        guard await arrival("canvas", after: time) else { throw Failure("A photo did not open.") }
        await pause(0.3)
        return time
    }

    private func scrolls(_ area: String, _ title: String) async throws {
        for (pass, forwards) in [("cold", true), ("warm", false)] {
            let times = try await scroll(area, horizontal: area == "filmstrip", forwards: forwards)
            record("\(title) scroll, " + pass, area, times)
            record("\(title) thumbnail, " + pass, "thumbnail", times)
        }
    }

    // MARK: Results

    private struct Stage: Codable {
        let title: String, area: String, stream: Bool, partial: Bool
        var inputs = [[Double]]()
    }
    private var stages = [Stage]()

    private func record(_ title: String, _ area: String, _ inputs: [Double], stream: Bool = true, partial: Bool = false) {
        let index = stages.firstIndex { $0.title == title } ?? stages.count
        if index == stages.count { stages.append(Stage(title: title, area: area, stream: stream, partial: partial)) }
        stages[index].inputs.append(inputs)
    }

    /// Time inside `range` when at least one wait for a renderer was open.
    private func rendering(_ area: String, _ range: ClosedRange<Double>) -> Double {
        var total = 0.0, reached = range.lowerBound
        for wait in waits where wait.area == area && wait.end > reached && wait.start < range.upperBound {
            total += max(0, min(wait.end, range.upperBound) - max(wait.start, reached))
            reached = max(reached, wait.end)
        }
        return total
    }

    var state: String {
        "Keyboard focus: \(window?.isKeyWindow == true) in \(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"), visible: \(window?.occlusionState.contains(.visible) == true), " +
            "sliders: \(WindowTiming.sliders.keys.sorted()), updates seen: \(Dictionary(grouping: frames) { $0.area + ($0.complete ? "" : " partial") + ($0.presented > 0 ? "" : " unpresented") }.mapValues(\.count))"
    }

    func writeRaw() throws {
        guard let path = ProcessInfo.processInfo.environment["SILVERGRAIN_TIMING_RAW"] else { return }
        try JSONEncoder().encode(Raw(stages: stages, frames: frames, waits: waits, passes: passes, refresh: refresh))
            .write(to: URL(fileURLWithPath: path))
    }

    private func report() throws {
        waits.sort { $0.start < $1.start }
        try writeRaw()
        func pick(_ values: [Double], _ part: Double) -> String {
            guard !values.isEmpty else { return "-" }
            return String(format: "%.1f", values.sorted()[max(0, Int((part * Double(values.count)).rounded(.up)) - 1)] * 1000)
        }
        var latency = "| Step | Samples | p50 | p95 | Worst | Refreshes without a new frame | Never shown |\n|---|---:|---:|---:|---:|---:|---:|\n"
        var split = "| Step | Render p50 | Render p95 | SwiftUI p50 | SwiftUI p95 | Screen p50 | Screen p95 | Main thread p95 | Main thread worst | Main thread turns per second |\n|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n"
        var lost = 0
        for stage in stages {
            var total = [Double](), render = [Double](), views = [Double](), screen = [Double](), busy = [Double]()
            var refreshes = 0, fresh = 0, missing = 0, length = 0.0
            defer { lost += missing }
            for inputs in stage.inputs {
                guard let first = inputs.first, let last = inputs.last else { continue }
                let shown = frames.filter { $0.area == stage.area && $0.presented > 0 && $0.committed >= first && ($0.complete || stage.partial) }
                func take(_ frame: Frame, since start: Double, waiting: Double) {
                    total.append(frame.presented - start)
                    render.append(waiting)
                    screen.append(frame.presented - frame.committed)
                    views.append(frame.committed - start - waiting)
                }
                if stage.area == "thumbnail" {
                    for frame in shown {
                        guard let start = frame.requested, (first...last).contains(start) else { continue }
                        let wait = waits.first { $0.area == "thumbnail" && $0.start == start }
                        take(frame, since: start, waiting: (wait?.end ?? start) - start)
                    }
                } else {
                    for input in inputs {
                        guard let frame = shown.lazy.filter({ $0.input >= input }).min(by: { $0.presented < $1.presented }) else { missing += 1; continue }
                        take(frame, since: input, waiting: rendering(stage.area, input...frame.committed))
                    }
                    let delay = shown.map { $0.presented - $0.committed }.sorted().dropFirst(shown.count / 2).first ?? 0
                    refreshes += Int(((last - first) / refresh).rounded())
                    fresh += Set(shown.map(\.presented).filter { (first + delay...last + delay).contains($0) }).count
                }
                length += last - first
                busy += passes.filter { $0.end > first && $0.start < last }.map { $0.end - $0.start }
            }
            let dropped = stage.stream && stage.area != "thumbnail" && refreshes > 0 ? "\(max(0, refreshes - fresh)) of \(refreshes)" : "-"
            latency += "| \(stage.title) | \(total.count) | \(pick(total, 0.5)) | \(pick(total, 0.95)) | \(pick(total, 1)) | \(dropped) | \(missing) |\n"
            split += "| \(stage.title) | " + [pick(render, 0.5), pick(render, 0.95), pick(views, 0.5), pick(views, 0.95), pick(screen, 0.5),
                                              pick(screen, 0.95), pick(busy, 0.95), pick(busy, 1),
                                              stage.stream && length > 0 ? String(Int((Double(busy.count) / length).rounded())) : "-"].joined(separator: " | ") + " |\n"
        }
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        let size = window.contentLayoutRect.size, canvas = waits.filter { $0.area == "canvas" }
        print("All times in ms.\n\n" + latency + "\n" + split)
        print("Peak memory footprint: \(status == 0 ? String(usage.ri_lifetime_max_phys_footprint >> 20) : "unknown") MiB")
        let used = canvas.filter(\.used).map { $0.end - $0.start }
        print("Develop renders started \(canvas.count), discarded \(canvas.count - used.count). Those shown took p50 \(pick(used, 0.5)), p95 \(pick(used, 0.95)) ms")
        print("Updates without a display time: \(frames.filter { $0.presented == 0 }.count) of \(frames.count)")
        print("Markers skipped by the screen and sent again: \(skipped)")
        print("Marker cost p95: \(pick(markers, 0.95)) ms")
        let inputs = stages.flatMap(\.inputs).joined().count
        print("Window \(Int(size.width)) x \(Int(size.height)) at \(window.backingScaleFactor)x, \(Int((1 / refresh).rounded())) Hz, \(ProcessInfo.processInfo.operatingSystemVersionString)")
        guard skipped * 20 <= frames.count else { throw Failure("The window was off screen for part of this run. Discard it.") }
        guard lost * 100 <= inputs else { throw Failure("\(lost) of \(inputs) inputs never reached the screen. Discard this run.") }
    }
}
