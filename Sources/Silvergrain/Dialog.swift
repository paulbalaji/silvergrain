import SwiftUI
import Grain
import UniformTypeIdentifiers

struct Dialog: View {
    let lib: Library
    let sheet: Sheet
    @ViewState private var name = ""
    @ViewState private var sources = [URL]()
    @ViewState private var destination: URL?
    @ViewState private var copy = false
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
        case .ingest: "Import photos"
        case .album: "New collection"
        case .credit: "Photographer"
        case .export: "Export selection"
        case .time: "Adjust capture time"
        case .rename: "Rename collection"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title2.bold())
            switch sheet {
            case .ingest:
                HStack {
                    Button("Choose files or folders…") { sources = panel(files: true) }
                    Text(sources.isEmpty ? "No source" : sources.count == 1 ? sources[0].path : "\(sources.count) sources")
                        .lineLimit(2).truncationMode(.middle)
                }
                Picker("Import mode", selection: $copy) {
                    Text("Reference in place").tag(false)
                    Text("Copy to folder").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                if copy { folder }
                TextField("Photographer · optional", text: $name)
                Text(copy ? "Copies files into one folder. Skips identical files already available in the catalogue or destination tree. Name conflicts are reported." :
                        "References files in their current location. Choose Copy for a removable card.")
                    .font(.callout).foregroundStyle(.secondary)
            case .export:
                folder
                Picker("Format", selection: $options.format) {
                    ForEach(ExportFormat.allCases, id: \.self) { Text($0.rawValue) }
                }
                if options.format != .raw {
                    Picker("Long edge", selection: $options.longEdge) {
                        Text("Full size").tag(0)
                        ForEach([1280, 2048, 3000, 4096, 6000], id: \.self) { Text("\($0) px").tag($0) }
                    }
                    Slider(value: $options.quality, in: 0.1...1, step: 0.01) {
                        Text("Quality \(Int((options.quality * 100).rounded()))%").monospacedDigit()
                    }
                }
                TextField("Filename prefix · blank keeps original name", text: $options.prefix)
                let names = (try? options.plan(lib.selection).flatMap(\.filenames)) ?? []
                Text(names.isEmpty ? "No matching outputs" : names.count == 1 ? names[0] : "\(names.count) files  ·  " + names.prefix(2).joined(separator: ", "))
                    .foregroundStyle(.secondary).lineLimit(2)
                Text("Existing files are skipped. JPEGs omit source EXIF and Develop settings.").font(.callout)
                if options.format != .jpeg {
                    Text("Selected RAWs are exact copies. They retain any existing location and embedded edits.").foregroundStyle(Color.amber)
                }
            case .album, .rename:
                TextField("Collection name", text: $name)
                    .onAppear { if sheet == .rename { name = lib.scope.title } }
            case .time:
                Picker("Change", selection: $mode) {
                    Text("Offset").tag(0)
                    Text("Set reference").tag(1)
                    Text("Reset").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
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
            HStack {
                if sheet != .ingest { Text("\(lib.selected.count) selected").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(sheet == .ingest ? "Import" : sheet == .export ? "Export" : "Save") {
                    submit()
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(24).frame(width: 470)
    }

    var folder: some View {
        HStack {
            Button("Choose destination…") { destination = panel(files: false).first }
            Text(destination?.path ?? "No folder").lineLimit(2).truncationMode(.middle)
        }
    }

    var valid: Bool {
        switch sheet {
        case .ingest: !sources.isEmpty && (!copy || destination != nil)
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
        case .ingest: lib.ingest(sources, destination: copy ? destination : nil, photographer: value)
        case .album: lib.change { $0.albums.insert(value) }
        case .time: if let correction { lib.change { correction.apply(to: &$0) } }
        case .rename: lib.replaceCollection(lib.scope.title, with: value)
        case .credit: lib.change { $0.photographer = value }
        case .export: if let destination { lib.export(to: destination, options: options) }
        }
    }

    func panel(files: Bool) -> [URL] {
        let dialog = NSOpenPanel()
        dialog.canChooseFiles = files
        dialog.canChooseDirectories = true
        dialog.allowsMultipleSelection = files
        dialog.canCreateDirectories = !files
        if files { dialog.allowedContentTypes = Imaging.extensions.compactMap { UTType(filenameExtension: $0) } }
        return dialog.runModal() == .OK ? dialog.urls : []
    }
}
