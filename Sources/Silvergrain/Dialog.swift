import SwiftUI
import Grain

struct Dialog: View {
    let lib: Library
    let sheet: Sheet
    @ViewState private var name = ""
    @ViewState private var destination: URL?
    @ViewState private var options = ExportOptions()

    @ViewState private var mode = 0
    @ViewState private var offset = "60"
    @ViewState private var target = ""

    var correction: TimeCorrection? {
        switch mode {
        case 0:
            guard let minutes = Int(offset),
                  (-5256000...5256000).contains(minutes) else { return nil }
            return .shift(seconds: minutes * 60)
        case 1: return TimeCorrection.align(from: lib.active?.displayCapture ?? "", to: target)
        default: return .reset
        }
    }

    var timePreview: [(String, String)] {
        guard let correction else { return [] }
        return lib.selection.compactMap { photo in
            correction.preview(photo).map { (photo.displayCapture, $0) }
        }
    }

    var title: String {
        switch sheet {
        case .ingest, .statistics: ""
        case .album: "New collection"
        case .credit: "Photographer"
        case .export: "Export selection"
        case .time: "Adjust capture time"
        case .rename: "Rename collection"
        }
    }

    var body: some View {
        StudioPresentation { space in
            let compact = sheet == .album || sheet == .rename || sheet == .credit
            let width = min(space.width, min(compact ? 420 : 580, max(390, space.width * 0.47)))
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
                    actions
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

    private var actions: some View {
        HStack {
            Text("\(lib.selected.count) selected").foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(sheet == .export ? "Export" : "Save") {
                submit()
            }.buttonStyle(StudioButtonStyle(primary: true)).keyboardShortcut(.defaultAction).disabled(!valid)
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 13) {
            switch sheet {
            case .ingest, .statistics: EmptyView()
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
                    StudioPicker("Change", selection: $mode, options: [0, 1, 2]) {
                        ["Offset", "Set reference", "Reset"][$0]
                    }
                }
                if mode == 0 {
                    TextField("Signed minutes", text: $offset)
                    Text("Minutes to add or subtract, e.g. -330").font(.caption)
                }
                if mode == 1 {
                    Text("Set the active photo’s time. The same shift applies to all selected photos.")
                    TextField("yyyy:MM:dd HH:mm:ss", text: $target).onAppear { target = lib.active?.displayCapture ?? "" }
                }
                let preview = timePreview
                if let first = preview.first {
                    Text(first.0 + " → " + first.1).monospacedDigit()
                }
                Text("\(preview.count) will change. Original EXIF stays intact.").foregroundStyle(.secondary)
            case .credit:
                TextField("Photographer · leave blank to remove", text: $name)
                    .onAppear { name = lib.active?.photographer ?? "" }
            }
        }
    }

    var valid: Bool {
        switch sheet {
        case .ingest, .statistics: false
        case .export: destination != nil && (try? options.plan(lib.selection).contains { !$0.filenames.isEmpty }) == true
        case .time: !timePreview.isEmpty
        case .rename: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !lib.albums.contains(name.trimmingCharacters(in: .whitespacesAndNewlines))
        case .album: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .credit: true
        }
    }

    func submit() {
        lib.sheet = nil
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch sheet {
        case .ingest, .statistics: break
        case .album: lib.change { $0.albums.insert(value) }
        case .time: if let correction { lib.change { correction.apply(to: &$0) } }
        case .rename: lib.replaceCollection(lib.scope.title, with: value)
        case .credit: lib.change { $0.photographer = value }
        case .export: if let destination { lib.export(to: destination, options: options) }
        }
    }
}
