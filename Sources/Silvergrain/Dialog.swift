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

    var title: String {
        switch sheet {
        case .ingest: "Import photos"
        case .album: "New collection"
        case .credit: "Photographer"
        case .export: "Export JPEGs"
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
                Text(copy ? "Copies files into one folder. Identical files in the destination tree are skipped. Name conflicts are reported." :
                        "References files in their current location. Choose Copy for a removable card.")
                    .font(.callout).foregroundStyle(.secondary)
            case .export:
                folder
                Picker("Long edge", selection: $options.longEdge) {
                    Text("Full size").tag(0)
                    ForEach([1280, 2048, 3000, 4096, 6000], id: \.self) { Text("\($0) px").tag($0) }
                }
                Slider(value: $options.quality, in: 0.1...1, step: 0.01) {
                    Text("Quality \(Int((options.quality * 100).rounded()))%").monospacedDigit()
                }
                TextField("Filename prefix · blank keeps original name", text: $options.prefix)
                if let photo = lib.active {
                    Text((try? options.filename(for: photo, index: 0)) ?? "Invalid prefix").foregroundStyle(.secondary)
                }
                Text("sRGB JPEG without source EXIF. Existing files are skipped.").font(.callout)
            case .album: TextField("Collection name", text: $name)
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
        case .export: destination != nil && !options.prefix.contains("/") && !options.prefix.contains(":")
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
