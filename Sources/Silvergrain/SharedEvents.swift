import SwiftUI
import Grain

struct SharedEvents {
    struct Pair: Identifiable {
        let id = UUID()
        var target = ""
        var reference = ""
    }

    var target = ""
    var reference = ""
    var pairs = [Pair(), Pair()]

    func suggestion(in selection: [Photo]) -> ClockSuggestion? {
        guard !target.isEmpty, !reference.isEmpty, target != reference else { return nil }
        let frames = Dictionary(uniqueKeysWithValues: selection.map { ($0.id, $0) })
        var evidence = [(Photo, Photo)]()
        for pair in pairs {
            guard let a = frames[pair.target], let b = frames[pair.reference],
                  a.exif?.serial == target, b.exif?.serial == reference else { return nil }
            evidence.append((a, b))
        }
        return TimeCorrection.suggest(evidence)
    }
}

struct SharedEventFields: View {
    let selection: [Photo]
    let engine: Imaging
    let originalRevision: Int
    @Binding var events: SharedEvents

    var body: some View {
        let timed = selection.filter { !$0.displayCapture.isEmpty && $0.exif?.serial?.isEmpty == false }
        let bodies = Dictionary(grouping: timed) { $0.exif?.serial ?? "" }
        let serials = bodies.keys.sorted()
        if serials.count < 2 {
            Text("Select timed photographs from two cameras with different body serials.")
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 10) {
                camera("Adjust", serials, bodies, selection: $events.target)
                camera("Reference", serials.filter { $0 != events.target }, bodies, selection: $events.reference)
                    .disabled(events.target.isEmpty)
            }
            .onChange(of: events.target) {
                let others = serials.filter { $0 != events.target }
                events.reference = others.count == 1 ? others[0] : ""
                events.pairs = [.init(), .init()]
            }
            .onChange(of: events.reference) { events.pairs = [.init(), .init()] }
            if let targets = bodies[events.target], let references = bodies[events.reference] {
                pairList(targets, references)
            }
        }
    }

    private func camera(_ title: String, _ options: [String], _ bodies: [String: [Photo]],
                        selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            StudioPicker(title, selection: selection, options: options) { serial in
                guard let first = bodies[serial]?.first else { return "Choose camera" }
                return MetadataField.body.label(MetadataField.body.value(of: first))
            }
        }
    }

    private func pairList(_ targets: [Photo], _ references: [Photo]) -> some View {
        let frames = Dictionary(uniqueKeysWithValues: (targets + references).map { ($0.id, $0) })
        let left = targets.map(\.id), right = references.map(\.id)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Pair the same moment on both cameras. Times include earlier adjustments.")
            ForEach($events.pairs) { $pair in
                let id = pair.id
                HStack(spacing: 8) {
                    frame("Adjust frame", left, frames, selection: $pair.target)
                    frame("Reference frame", right, frames, selection: $pair.reference)
                    Button {
                        events.pairs.removeAll { $0.id == id }
                    } label: {
                        Image(systemName: "minus").frame(width: 20, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(events.pairs.count <= 2)
                    .help("Remove event").accessibilityLabel("Remove event")
                }
            }
            Button("Add event") { events.pairs.append(.init()) }
                .disabled(events.pairs.count >= min(left.count, right.count))
            if events.pairs.allSatisfy({ !$0.target.isEmpty && !$0.reference.isEmpty }) {
                if let suggestion = events.suggestion(in: selection) {
                    if suggestion.seconds == 0 { Text("The clocks already agree.").foregroundStyle(.secondary) }
                } else {
                    Text("No clear offset. Check for reused frames or conflicting times.")
                        .foregroundStyle(Color.selectionInk)
                }
            }
        }
    }

    private func frame(_ title: String, _ ids: [String], _ frames: [String: Photo],
                       selection: Binding<String>) -> some View {
        VStack(spacing: 3) {
            ZStack {
                Color.black
                if let photo = frames[selection.wrappedValue] {
                    FrameView(engine: engine, photo: photo, edge: 640, originalRevision: originalRevision)
                        .help(photo.url.path)
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }.frame(height: 64).clipped()
            StudioPicker(title, selection: selection, options: ids) { id in
                guard let photo = frames[id] else { return "Choose frame" }
                return "\(photo.displayCapture.suffix(8))  ·  \(photo.name)"
            }
        }
    }
}
