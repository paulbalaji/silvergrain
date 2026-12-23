import SwiftUI
import Grain

struct Dialog: View {
    let lib: Library
    let sheet: Sheet
    @ViewState private var name = ""
    @ViewState private var destination: URL?
    @ViewState private var options = ExportOptions()

    private enum ClockMode: String, CaseIterable {
        case offset = "Offset", reference = "Set reference", events = "Shared events", reset = "Reset"
    }

    @ViewState private var mode = ClockMode.offset
    @ViewState private var offset = "60"
    @ViewState private var target = ""
    @ViewState private var events = SharedEvents()

    private struct TimePlan {
        let correction: TimeCorrection
        let targets: Set<String>
        let before, after: String
        let suggestion: ClockSuggestion?
    }

    private var timePlan: TimePlan? {
        guard sheet == .time else { return nil }
        let selection = lib.selection
        let correction: TimeCorrection
        var review: ClockSuggestion?
        switch mode {
        case .offset:
            guard let minutes = Int(offset),
                  (-5256000...5256000).contains(minutes) else { return nil }
            correction = .shift(seconds: minutes * 60)
        case .reference:
            guard let shift = TimeCorrection.align(from: lib.active?.displayCapture ?? "", to: target) else { return nil }
            correction = shift
        case .events:
            guard let suggestion = events.suggestion(in: selection) else { return nil }
            correction = .shift(seconds: suggestion.seconds)
            review = suggestion
        case .reset: correction = .reset
        }
        let targets = review?.targets(in: selection) ?? selection.filter { correction.preview($0) != nil }
        guard let first = targets.first, let after = correction.preview(first) else { return nil }
        return TimePlan(correction: correction, targets: Set(targets.map(\.id)), before: first.displayCapture,
                        after: after, suggestion: review)
    }

    var title: String {
        switch sheet {
        case .ingest, .statistics, .findOriginals: ""
        case .album: "New collection"
        case .credit: "Photographer"
        case .export: "Export selection"
        case .time: "Adjust capture time"
        case .rename: "Rename collection"
        }
    }

    var body: some View {
        let plan = timePlan
        return StudioPresentation { space in
            let compact = sheet == .album || sheet == .rename || sheet == .credit
            let normal = min(compact ? 420 : 580, max(390, space.width * 0.47))
            let width = min(space.width, sheet == .time && mode == .events ? 580 : normal)
            HStack(spacing: 1) {
                if sheet == .export {
                    ImportBrowser(folder: Binding(get: { destination ?? .picturesDirectory },
                                                  set: { destination = $0 }), title: "Destination")
                        .frame(width: 225)
                }
                VStack(alignment: .leading, spacing: 13) {
                    Text(title).font(.system(size: 16, weight: .medium))
                    Divider()
                    StudioForm { fields }
                    Divider()
                    if sheet == .time { timeSummary(plan) }
                    actions(plan)
                }
                .padding(space.height < 400 ? 12 : 20)
                .frame(width: width)
            }
            .font(.system(size: 12)).buttonStyle(StudioButtonStyle())
            .textFieldStyle(StudioFieldStyle()).toggleStyle(StudioToggleStyle())
            .frame(height: sheet == .export ? min(550, space.height) : nil)
            .background(Color.panel).border(.black).contentShape(Rectangle())
        }
    }

    private func actions(_ plan: TimePlan?) -> some View {
        HStack {
            Text("\(lib.selected.count) selected").foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(sheet == .export ? "Export" : "Save") {
                submit(plan)
            }.buttonStyle(StudioButtonStyle(primary: true)).keyboardShortcut(.defaultAction).disabled(!valid(plan))
        }
    }

    private func timeSummary(_ plan: TimePlan?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let suggestion = plan?.suggestion {
                let seconds = abs(suggestion.seconds)
                let shift = String(format: "%@%02d:%02d:%02d", suggestion.seconds < 0 ? "−" : "+",
                                   seconds / 3600, seconds / 60 % 60, seconds % 60)
                Text("\(shift)  ·  \(suggestion.support) supporting events  ·  \(suggestion.residual) s max. drift")
                    .monospacedDigit().foregroundStyle(Color.selectionInk)
                Text("Adjust \(plan?.targets.count ?? 0) selected frames from \(suggestion.targetSerial) only.")
                    .lineLimit(1).truncationMode(.middle)
            } else if mode == .events {
                Text("Match at least two distinct events. Only the camera under Adjust will change.")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(plan?.targets.count ?? 0) will change. Original EXIF stays intact.").foregroundStyle(.secondary)
            }
            if let plan {
                Text(plan.before + " → " + plan.after).monospacedDigit()
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 13) {
            switch sheet {
            case .ingest, .statistics, .findOriginals: EmptyView()
            case .export:
                Text(destination?.path ?? "Select a destination on the left")
                    .lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
                HStack {
                    Text("Format").frame(width: 79, alignment: .trailing)
                    StudioPicker("Format", selection: $options.format, options: ExportFormat.allCases, title: { $0.rawValue })
                }
                if options.format != .raw {
                    HStack {
                        Text("Long edge").frame(width: 79, alignment: .trailing)
                        StudioPicker("Long edge", selection: $options.longEdge,
                                     options: [0, 1280, 2048, 3000, 4096, 6000]) {
                            $0 == 0 ? "Full size" : "\($0) px"
                        }
                    }
                    HStack {
                        Text("Quality").frame(width: 79, alignment: .trailing)
                        DevelopRail("Quality", value: $options.quality, range: 0.1...1, neutral: 0.92, digits: 2)
                        Text(options.quality, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                }
                TextField("Filename prefix · blank keeps original name", text: $options.prefix)
                let names = (try? options.plan(lib.selection).flatMap(\.filenames)) ?? []
                Text(names.isEmpty ? "No matching outputs" : names.count == 1 ? names[0] : "\(names.count) files  ·  " + names.prefix(2).joined(separator: ", "))
                    .foregroundStyle(.secondary).lineLimit(2)
                Text("Existing files are skipped. JPEGs omit source EXIF and Develop settings.").font(.callout)
                if options.format != .jpeg {
                    Text("Selected RAWs are exact copies. They retain any existing location and embedded edits.").foregroundStyle(Color.selectionInk)
                }
            case .album, .rename:
                TextField("Collection name", text: $name)
                    .onAppear { if sheet == .rename { name = lib.scope.title } }
            case .time:
                HStack {
                    Text("Change")
                    StudioPicker("Change", selection: $mode, options: ClockMode.allCases) { $0.rawValue }
                }
                if mode == .offset {
                    TextField("Signed minutes", text: $offset)
                    Text("Minutes to add or subtract, e.g. -330").font(.caption)
                }
                if mode == .reference {
                    Text("Set the active photo’s time. The same shift applies to all selected photos.")
                    TextField("yyyy:MM:dd HH:mm:ss", text: $target).onAppear { target = lib.active?.displayCapture ?? "" }
                }
                if mode == .events {
                    SharedEventFields(selection: lib.selection, engine: lib.viewer, events: $events)
                }
            case .credit:
                TextField("Photographer · leave blank to remove", text: $name)
                    .onAppear { name = lib.active?.photographer ?? "" }
            }
        }
    }

    private func valid(_ plan: TimePlan?) -> Bool {
        switch sheet {
        case .ingest, .statistics, .findOriginals: false
        case .export: destination != nil && (try? options.plan(lib.selection).contains { !$0.filenames.isEmpty }) == true
        case .time: plan != nil
        case .rename: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !lib.albums.contains(name.trimmingCharacters(in: .whitespacesAndNewlines))
        case .album: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .credit: true
        }
    }

    private func submit(_ plan: TimePlan?) {
        lib.sheet = nil
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch sheet {
        case .ingest, .statistics, .findOriginals: break
        case .album: lib.change { $0.albums.insert(value) }
        case .time:
            if let plan { lib.change(plan.targets) { plan.correction.apply(to: &$0) } }
        case .rename: lib.replaceCollection(lib.scope.title, with: value)
        case .credit: lib.change { $0.photographer = value }
        case .export: if let destination { lib.export(to: destination, options: options) }
        }
    }
}
