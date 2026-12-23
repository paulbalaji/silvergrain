import SwiftUI
import Grain

struct FrameView: View {
    let engine: Imaging
    let photo: Photo
    let edge: Int
    var before = false
    var clipping = false
    var sampling: ((CGPoint) -> Void)?
    @ViewState private var rendered: (request: Request, image: CGImage)?
    @ViewState private var failure: (request: Request, reason: String)?
    @ViewState private var loading: Request?

    private struct Request: Equatable {
        let path, digest: String
        let edge: Int
        let before: Bool
        let edits: Edits

        func sameSource(as other: Request) -> Bool {
            path == other.path && digest == other.digest && before == other.before && edge == other.edge
        }
    }

    var body: some View {
        let request = Request(path: photo.id, digest: photo.digest, edge: edge,
                              before: before, edits: before ? Edits() : photo.edits)
        let ready = rendered?.request == request ? rendered?.image
            : engine.cachedPreview(photo, edge: edge, original: before)
        // Keep the last complete edit until its replacement arrives. Across
        // selections, use only the new photograph's matching filmstrip pixels.
        let retained = rendered?.request.sameSource(as: request) == true ? rendered?.image : nil
        let image = ready ?? retained ?? (edge == 640 ? nil : engine.cachedPreview(photo, edge: 640, original: before))
        let error = failure?.request == request ? failure?.reason : nil

        // Attach the render task to a stable parent, not the changing children.
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay { if clipping { ClippingOverlay(image: image) } }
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
            if let error {
                Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                    .padding(4).background(.black.opacity(0.65)).help(error)
            }
        }
        .task(id: request, priority: edge == 2048 ? .userInitiated : .medium) {
            failure = nil
            loading = nil
            do {
                let result: CGImage
                if let ready { result = ready }
                else { result = try await engine.preview(photo, edge: edge, original: before) }
                try Task.checkCancellation()
                rendered = (request, result)
            } catch {
                if !Task.isCancelled { failure = (request, error.localizedDescription) }
            }
        }
    }
}
