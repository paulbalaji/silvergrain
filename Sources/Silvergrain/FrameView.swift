import SwiftUI
import Grain
import GrainZig

struct FrameView: View {
    let engine: Imaging
    let photo: Photo
    let edge: Int
    var originalRevision = 0
    var before = false
    var clipping = false
    var cropEditor: Library?
    var sampling: ((CGPoint) -> Void)?
    @ViewState private var rendered: (request: Request, image: CGImage, outdated: Bool, revision: Int)?
    @ViewState private var failure: (request: Request, revision: Int, reason: String)?
    @ViewState private var loading: Request?

    private struct Request: Equatable {
        let path, digest: String
        let edge: Int
        let originalRevision: Int
        let before: Bool
        var edits: Edits

        func sameSource(as other: Request) -> Bool {
            path == other.path && digest == other.digest && before == other.before && edge == other.edge
        }
    }

    // A RAW exposure decode may take longer than the interval between
    // pointer events. Keep that task alive until it publishes a frame.
    // Its completion starts only the latest pending exposure. All other
    // changes (including switching photographs) still cancel immediately.
    private enum Work: Equatable {
        case frame(Request)
        case retry(Request, Int)
        case exposure(Request, completed: Request?, failed: Request?)
    }

    private func work(_ request: Request, ready: Bool) -> Work {
        guard !ready, photo.isRaw, edge == 2048, request.edits.exposure != 0 else { return .frame(request) }
        var base = request
        base.edits.exposure = 0
        return .exposure(base, completed: rendered?.request, failed: failure?.request)
    }

    var body: some View {
        let request = Request(path: photo.id, digest: photo.digest, edge: edge,
                              originalRevision: photo.retryPreviewOnReconnect(edge: edge, original: before) ? originalRevision : 0,
                              before: before, edits: before ? Edits() : photo.edits)
        let outdated = rendered?.request == request && rendered?.outdated == true && rendered?.revision != originalRevision
        let ready = outdated ? nil : rendered?.request == request ? rendered?.image
            : engine.cachedPreview(photo, edge: edge, original: before)
        // Keep the last complete edit until its replacement arrives. Across
        // selections, use only the new photograph's matching filmstrip pixels.
        let retained = rendered?.request.sameSource(as: request) == true ? rendered?.image : nil
        let image = ready ?? retained ?? (edge == 640 ? nil : engine.cachedPreview(photo, edge: 640, original: before))
        let failed = failure?.request == request ? failure : nil
        let retry = photo.retryFailedThumbnail(edge: edge, failedAt: failed?.revision, revision: originalRevision)
        let error = retry ? nil : failed?.reason
        let task = retry || outdated ? Work.retry(request, originalRevision) : work(request, ready: ready != nil)

        #if TIMING
        let input = WindowTiming.input
        let _ = WindowTiming.frame(image, edge: edge, photo: photo.id, current: ready != nil,
                                   complete: ready != nil || retained != nil, input: input)
        #endif
        // Attach the render task to a stable parent, not the changing children.
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay { if clipping { ClippingOverlay(image: image) } }
                    .overlay {
                        if let cropEditor, !before, error == nil,
                           ready != nil || (retained != nil && rendered?.request.edits.turns == request.edits.turns &&
                                           rendered?.request.edits.framing == request.edits.framing &&
                                           rendered?.request.edits.crop == request.edits.crop),
                           cropEditor.cropEdits.framing == nil {
                            CropGuide(lib: cropEditor, image: image, id: photo.id)
                                .id(photo.id)
                        }
                    }
                    .overlay {
                        if let sampling, ready != nil, error == nil {
                            GeometryReader { geo in
                                Color.clear.contentShape(Rectangle()).onTapGesture { pt in
                                    sampling(CGPoint(x: pt.x / geo.size.width, y: pt.y / geo.size.height))
                                }
                            }
                        }
                    }
            } else if error == nil {
                Color.clear
                    .overlay { if loading == request { ProgressView().controlSize(.small) } }
                    .task(id: request) {
                        do {
                            try await Task.sleep(for: .milliseconds(180))
                            loading = request
                        } catch { /* The frame arrived or the request changed. */ }
                    }
            }
            if error == nil, rendered?.request.sameSource(as: request) == true, rendered?.outdated == true {
                Label("Preview out of date", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .padding(4).background(.black.opacity(0.65))
                    .help("Silvergrain can’t read the original, so this preview may differ from your export. Reconnect the original to update it.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(4)
            }
            if let error {
                Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                    .padding(4).background(.black.opacity(0.65)).help(error)
            }
        }
        .task(id: task, priority: edge == 2048 ? .userInitiated : .medium) {
            guard error == nil, outdated || rendered?.request != request else { return }
            loading = nil
            #if TIMING
            let requested = CACurrentMediaTime()
            defer {
                if ready == nil, let area = WindowTiming.area(edge) {
                    WindowTiming.waited(area, requested, CACurrentMediaTime(), !Task.isCancelled)
                }
            }
            #endif
            do {
                let result: Imaging.Preview
                if let ready { result = (ready, false) }
                else {
                    // Keep Navigator from starting a second RAW decode during a drag.
                    if edge == 512, photo.isRaw, request.edits.exposure != 0, retained != nil {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    result = try await engine.load(photo, edge: edge, original: before)
                }
                try Task.checkCancellation()
                #if TIMING
                if ready == nil { WindowTiming.rendered(result, edge: edge, input: input, requested: requested) }
                #endif
                failure = nil
                rendered = (request, result.image, result.outdated, originalRevision)
            } catch {
                if !Task.isCancelled { failure = (request, originalRevision, error.localizedDescription) }
            }
        }
    }
}

// Use the same crop planner as export. Only the overlay moves during a pan,
// so the main preview can keep its uncropped pixels.
private struct CropGuide: View {
    let lib: Library
    let image: CGImage
    let id: String
    @GestureState private var dragging = false
    @ViewState private var origin: CGPoint?

    var body: some View {
        GeometryReader { area in
            let rect = bounds(in: area.size)
            Canvas { context, size in
                var mask = Path(CGRect(origin: .zero, size: size))
                mask.addRect(rect)
                context.fill(mask, with: .color(.black.opacity(0.62)), style: FillStyle(eoFill: true))
                var grid = Path()
                for fraction in [1.0 / 3, 2.0 / 3] {
                    let x = rect.minX + fraction * rect.width
                    let y = rect.minY + fraction * rect.height
                    grid.move(to: CGPoint(x: x, y: rect.minY))
                    grid.addLine(to: CGPoint(x: x, y: rect.maxY))
                    grid.move(to: CGPoint(x: rect.minX, y: y))
                    grid.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
                context.stroke(grid, with: .color(.black.opacity(0.4)), lineWidth: 1.5)
                context.stroke(grid, with: .color(.white.opacity(0.8)), lineWidth: 0.65)
                context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { event in
                    guard lib.cropTool, lib.current == id, lib.cropEdits.crop != .original else { return }
                    let start = origin ?? CGPoint(x: lib.cropEdits.centerX, y: lib.cropEdits.centerY)
                    if origin == nil { origin = start }
                    var edits = lib.cropEdits
                    edits.centerX = sg_crop_position(start.x, event.translation.width, area.size.width - rect.width)
                    edits.centerY = sg_crop_position(start.y, event.translation.height, area.size.height - rect.height)
                    lib.cropEdits = edits
                })
            .onChange(of: dragging) { _, active in if !active { origin = nil } }
            .help("Choose an aspect, then drag to position the crop. Return applies it. Escape cancels.")
        }
    }

    private func bounds(in size: CGSize) -> CGRect {
        let edits = lib.cropEdits
        var extent = sg_render_rect(x: 0, y: 0, width: Double(image.width), height: Double(image.height))
        var crop = sg_render_rect()
        guard let ratio = edits.crop.ratio,
              sg_render_crop(&extent, ratio, edits.centerX, edits.centerY, &crop) == 0 else {
            return CGRect(origin: .zero, size: size)
        }
        // Core Image uses a bottom-left origin. SwiftUI measures from the top.
        let x = size.width / extent.width, y = size.height / extent.height
        return CGRect(x: crop.x * x, y: (extent.height - crop.height - crop.y) * y,
                      width: crop.width * x, height: crop.height * y)
    }
}
