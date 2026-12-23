import SwiftUI
import Grain
import UniformTypeIdentifiers

struct Dialog: View {
    let lib: Library
    let sheet: Sheet
    @ViewState private var name = ""
    @ViewState private var sources = [URL]()
    @ViewState private var destination: URL?
    @ViewState private var showingSources = false
    @ViewState private var copy = false
    @ViewState private var byPhotographer = false
    @ViewState private var importError: String?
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
        StudioPresentation { space in
            let compact = sheet == .album || sheet == .rename || sheet == .credit
            let width = min(space.width, min(compact ? 420 : 580, max(390, space.width * 0.47)))
            VStack(alignment: .leading, spacing: 13) {
                Text(title).font(.system(size: 16, weight: .medium))
                Divider()
                StudioForm { fields }
                Divider()
                actions
            }
            .font(.system(size: 12)).buttonStyle(StudioButtonStyle())
            .textFieldStyle(StudioFieldStyle()).toggleStyle(StudioToggleStyle())
            .padding(space.height < 400 ? 12 : 20)
            .frame(width: width).frame(maxHeight: space.height).background(Color.panel)
        }
    }

    private var actions: some View {
        HStack {
            if sheet != .ingest { Text("\(lib.selected.count) selected").foregroundStyle(.secondary) }
            Spacer()
            Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(sheet == .ingest ? "Import" : sheet == .export ? "Export" : "Save") {
                submit()
            }.buttonStyle(StudioButtonStyle(primary: true)).keyboardShortcut(.defaultAction).disabled(!valid)
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 13) {
            switch sheet {
            case .ingest:
                importForm
            case .export:
                folder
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

    private var photographerFolder: String? { byPhotographer ? name : nil }

    private var importPath: URL? {
        guard let destination else { return nil }
        return try? CardImport.destination(in: destination, photographer: photographerFolder)
    }

    private var importForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("Choose files or folders…") {
                    let selection = panel(files: true)
                    guard !selection.isEmpty else { return }
                    let parents = Set(selection.map { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() })
                    selectSources(selection, cards: Set(parents.compactMap { CardImport.volume(containing: $0) }))
                }
                if sources.isEmpty { Text("No source").foregroundStyle(.secondary) }
                else if sources.count == 1 { Text(sources[0].path).lineLimit(2).truncationMode(.middle) }
                else {
                    Button("\(sources.count) sources") { showingSources = true }
                        .popover(isPresented: $showingSources) {
                            StudioPresentation { space in
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 6) {
                                        ForEach(sources, id: \.self) { Text($0.path).textSelection(.enabled) }
                                    }
                                }
                                .padding(12)
                                .frame(width: min(space.width, min(500, max(320, space.width * 0.4))),
                                       height: min(320, space.height * 0.5))
                                .background(Color.panel)
                            }
                        }
                }
            }
            HStack {
                Text("Import mode").frame(width: 83, alignment: .leading)
                StudioPicker("Import mode", selection: $copy, options: [false, true]) {
                    $0 ? "Copy to folder" : "Reference in place"
                }
            }
            HStack {
                Text("Photographer").frame(width: 83, alignment: .leading)
                TextField(byPhotographer && copy ? "Name for subfolder" : "Optional", text: $name)
                    .accessibilityLabel("Photographer")
                if !lib.credits.isEmpty {
                    let existing = Binding<String?>(get: { nil }, set: { if let value = $0 { name = value } })
                    StudioPicker("Existing photographer", selection: existing, options: lib.credits.map(Optional.some)) {
                        $0 ?? "Existing"
                    }.frame(width: 90)
                }
            }
            if copy {
                folder
                Toggle("Use a subfolder named after the photographer", isOn: $byPhotographer)
                if let importPath {
                    Text("Copy to \(importPath.path)").textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                } else if byPhotographer && destination != nil {
                    Text("Enter one folder name without slashes, colons or a leading dot.").font(.caption)
                }
            }
            if let importError { Text(importError).foregroundStyle(Color.selectionInk) }
            Text(copy ? "Files with matching contents are skipped. Conflicting filenames are reported." :
                    "References files in their current location. Choose Copy for a removable card.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear {
            guard let card = lib.offeredCard else { return }
            guard let folder = CardImport.cameraFolder(on: card) else {
                importError = "Card unavailable. Choose another source."
                return
            }
            selectSources([folder], cards: [card])
        }
        .onChange(of: name) { importError = nil }
        .onChange(of: destination) { importError = nil }
        .onChange(of: copy) { importError = nil }
        .onChange(of: byPhotographer) { importError = nil }
    }

    private func selectSources(_ selection: [URL], cards: Set<URL>) {
        if cards != lib.importCards { name = "" }
        lib.offeredCard = nil
        lib.importCards = cards
        sources = selection
        importError = nil
        if !cards.isEmpty {
            copy = true
            byPhotographer = true
            if destination == nil { destination = lib.lastCardDestination }
        }
    }

    var folder: some View {
        HStack {
            Button("Choose destination…") {
                if let folder = panel(files: false).first { destination = folder }
            }
            Text(destination?.path ?? "No folder").lineLimit(2).truncationMode(.middle)
        }
    }

    var valid: Bool {
        switch sheet {
        case .ingest: lib.job == nil && !sources.isEmpty && (!copy || importPath != nil)
        case .export: destination != nil && (try? options.plan(lib.selection).contains { !$0.filenames.isEmpty }) == true
        case .time: !timePreview.isEmpty
        case .rename: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !lib.albums.contains(name.trimmingCharacters(in: .whitespacesAndNewlines))
        case .album: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .credit: true
        }
    }

    func submit() {
        var target: URL?
        if sheet == .ingest, copy {
            guard let destination else { return }
            do {
                target = try CardImport.prepare(in: destination, photographer: photographerFolder, cards: lib.importCards)
                if !lib.importCards.isEmpty { lib.lastCardDestination = destination }
            } catch {
                importError = error.localizedDescription
                return
            }
        }
        lib.sheet = nil
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch sheet {
        case .ingest: lib.ingest(sources, destination: target, photographer: value)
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
