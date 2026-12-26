import SwiftUI
import Grain

struct Dialog: View {
    let lib: Library
    let sheet: Sheet
    @ViewState private var name = ""
    @ViewState private var destination: URL?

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
        case .ingest, .statistics, .findOriginals, .copySettings, .syncSettings, .export: ""
        case .album: "New collection"
        case .credit: "Photographer"
        case .time: "Adjust capture time"
        case .rename: "Rename collection"
        }
    }

    var body: some View {
        let plan = timePlan
        return GeometryReader { area in
            let space = CGSize(width: max(1, area.size.width - 24), height: max(1, area.size.height - 28))
            let compact = sheet == .album || sheet == .rename || sheet == .credit
            let normal = min(compact ? 420 : 580, max(390, space.width * 0.47))
            let width = min(space.width, sheet == .time && mode == .events ? 580 : normal)
            HStack(spacing: 1) {
                if sheet == .export {
                    ImportBrowser(folder: Binding(get: { destination ?? .picturesDirectory },
                                                  set: { destination = $0 }), title: "Destination")
                        .frame(width: 225)
                    ExportPanel(lib: lib, destination: destination)
                        .frame(width: min(580, max(1, space.width - 226)))
                } else {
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
            }
            .font(.system(size: 12)).buttonStyle(StudioButtonStyle())
            .textFieldStyle(StudioFieldStyle()).toggleStyle(StudioToggleStyle())
            .frame(height: sheet == .export ? min(630, space.height) : nil)
            .background(Color.panel).border(.black).contentShape(Rectangle())
            .position(x: area.size.width / 2, y: area.size.height / 2)
        }
    }

    private func actions(_ plan: TimePlan?) -> some View {
        HStack {
            Text("\(lib.selected.count) selected").foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
            Button("Save") {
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
            case .ingest, .statistics, .findOriginals, .copySettings, .syncSettings, .export: EmptyView()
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
                    SharedEventFields(selection: lib.selection, engine: lib.viewer, originalRevision: lib.originalRevision, events: $events)
                }
            case .credit:
                TextField("Photographer · leave blank to remove", text: $name)
                    .onAppear { name = lib.active?.photographer ?? "" }
            }
        }
    }

    private func valid(_ plan: TimePlan?) -> Bool {
        switch sheet {
        case .ingest, .statistics, .findOriginals, .copySettings, .syncSettings, .export: false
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
        case .ingest, .statistics, .findOriginals, .copySettings, .syncSettings, .export: break
        case .album: lib.change { $0.albums.insert(value) }
        case .time:
            if let plan { lib.change(plan.targets) { plan.correction.apply(to: &$0) } }
        case .rename: lib.replaceCollection(lib.scope.title, with: value)
        case .credit: lib.change { $0.photographer = value }
        }
    }
}

private struct ExportPanel: View {
    let lib: Library
    let destination: URL?
    @ViewState private var options = ExportOptions()
    @ViewState private var start = "1"
    @ViewState private var limitSize = false
    @ViewState private var kilobytes = "1000"
    @ViewState private var edgePreset: Int? = 0
    @ViewState private var customEdge = "2048"
    @ViewState private var collapsed = Set<String>()
    @AppStorage("openExportsInJPEGmini") private var rememberJPEGmini = false
    @ViewState private var jpegminiAvailable = false
    @ViewState private var openInJPEGmini = false
    @AppStorage("matchLightroomExports") private var rememberLightroom = false
    @ViewState private var lightroom: URL?
    @ViewState private var matchLightroom = false

    private var renaming: Bool { !options.prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var includesJPEG: Bool { options.format != .raw }
    private var sendJPEGs: Bool { includesJPEG && jpegminiAvailable && openInJPEGmini }

    private var preview: (text: String, options: ExportOptions?) {
        var export = options
        if renaming {
            guard let number = Int(start) else { return ("Enter a valid starting number.", nil) }
            export.startNumber = number
        }
        if includesJPEG {
            export.lightroom = matchLightroom ? lightroom : nil
            if limitSize {
                guard let kb = Int(kilobytes), let bytes = ExportOptions.byteLimit(kilobytes: kb) else {
                    return ("File Settings · Enter a positive whole number of KB.", nil)
                }
                export.maxJPEGBytes = bytes
            }
            if let edgePreset {
                export.longEdge = edgePreset
            } else {
                guard let edge = Int(customEdge), (1...100_000).contains(edge) else {
                    return ("Image Sizing · Enter a long edge from 1 to 100,000 px.", nil)
                }
                export.longEdge = edge
            }
        }
        do {
            let names = try export.plan(lib.selection).flatMap(\.filenames)
            guard let first = names.first else { return ("No matching outputs", nil) }
            let label = names.count == 1 ? first : "\(names.count) files  ·  " + names.prefix(2).joined(separator: ", ")
            return (label, export)
        } catch {
            return (error.localizedDescription, nil)
        }
    }

    var body: some View {
        let plan = preview
        VStack(alignment: .leading, spacing: 8) {
            Text("Export selection").font(.system(size: 16, weight: .medium))
            ScrollView {
                VStack(spacing: 1) {
                    section("Export Location") {
                        row("Folder") {
                            Text(destination?.path ?? "Select a destination on the left")
                                .lineLimit(2).truncationMode(.middle).help(destination?.path ?? "Choose a folder")
                        }
                        row("Existing files") { Text("Skip").foregroundStyle(.secondary) }
                    }
                    section("File Naming") {
                        row("Prefix") {
                            TextField("Leave blank to keep original names", text: $options.prefix)
                                .accessibilityLabel("Filename prefix")
                        }
                        if renaming {
                            row("Start number") {
                                TextField("1", text: $start).frame(width: 90)
                                    .monospacedDigit().accessibilityLabel("Start number")
                                Toggle("Pad to four digits", isOn: $options.padSequence)
                            }
                        }
                        row("Example") {
                            Text(plan.options == nil ? "—" : plan.text).lineLimit(2).truncationMode(.middle)
                                .foregroundStyle(.secondary).help(plan.text)
                        }
                    }
                    fileSettings
                    postProcessing
                }.fixedSize(horizontal: false, vertical: true)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            if plan.options == nil {
                Text(plan.text).foregroundStyle(Color.selectionInk).fixedSize(horizontal: false, vertical: true)
            }
            if sendJPEGs {
                Text("JPEGmini Pro may replace exported JPEGs depending on its settings.")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.selectionInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("\(lib.selected.count) selected").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Export") {
                    guard let destination, let export = plan.options else { return }
                    if includesJPEG && jpegminiAvailable { rememberJPEGmini = openInJPEGmini }
                    if includesJPEG && lightroom != nil { rememberLightroom = matchLightroom }
                    lib.sheet = nil
                    lib.export(to: destination, options: export, openInJPEGmini: sendJPEGs)
                }
                .buttonStyle(StudioButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
                .disabled(destination == nil || plan.options == nil)
            }
        }
        .padding(14)
        .onAppear {
            jpegminiAvailable = JPEGmini.application != nil
            openInJPEGmini = jpegminiAvailable && rememberJPEGmini
            lightroom = Library.lightroomResources
            matchLightroom = lightroom != nil && rememberLightroom
        }
    }

    @ViewBuilder private var fileSettings: some View {
        section("File Settings") {
            row("Format") {
                StudioPicker("Format", selection: $options.format, options: ExportFormat.allCases) { $0.rawValue }
            }
            if includesJPEG {
                row(limitSize ? "Max quality" : "JPEG quality") {
                    DevelopRail(limitSize ? "Maximum quality" : "Quality", value: $options.quality,
                                range: 0.1...1, neutral: 0.92, digits: 2)
                    Text(options.quality, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                row("RAW profile") {
                    Toggle("Match Lightroom", isOn: $matchLightroom)
                        .disabled(lightroom == nil).opacity(lightroom == nil ? 0.6 : 1)
                        .help("Use Lightroom Classic’s default profile on supported RAWs with only crop or rotation edits. " +
                              "Everything else uses the standard export. Develop won’t show this profile.")
                    if lightroom == nil {
                        Text("Lightroom Classic was not found.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                row("File size") {
                    Toggle("Limit to", isOn: $limitSize).accessibilityLabel("Limit JPEG file size")
                    TextField("1000", text: $kilobytes).frame(width: 90).monospacedDigit()
                        .accessibilityLabel("Maximum KB per JPEG")
                        .disabled(!limitSize).opacity(limitSize ? 1 : 0.5)
                    Text("KB").foregroundStyle(.secondary).help("1 KB = 1,000 bytes")
                }
                if limitSize {
                    row("") {
                        Text("Quality can drop to 10%. JPEGs that still exceed the limit won’t be written.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        if includesJPEG {
            section("Image Sizing") {
                row("Long edge") {
                    StudioPicker("Long edge", selection: $edgePreset, options: [0, 1280, 2048, 3000, 4096, 6000, nil]) { edge in
                        guard let edge else { return "Custom…" }
                        return edge == 0 ? "Full size" : "\(edge) px"
                    }
                    if edgePreset == nil {
                        TextField("2048", text: $customEdge).frame(width: 76).monospacedDigit()
                            .accessibilityLabel("Long edge in pixels")
                        Text("px").foregroundStyle(.secondary)
                    }
                    if edgePreset != 0 {
                        Text("Don’t enlarge").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        section("Metadata") {
            if includesJPEG {
                row("JPEG") { Text("Omit source EXIF and Develop settings.") }
            }
            if options.format != .jpeg {
                row("Original RAW") {
                    Text("Exact copies retain location data and embedded edits.").foregroundStyle(Color.selectionInk)
                }
            }
        }
    }

    private var postProcessing: some View {
        let available = includesJPEG && jpegminiAvailable
        return section("Post-Processing") {
            row("After Export") {
                StudioPicker("After Export", selection: available ? $openInJPEGmini : .constant(false),
                             options: [false, true]) { $0 ? "Open in JPEGmini Pro" : "Do Nothing" }
                    .disabled(!available).opacity(available ? 1 : 0.6)
                if !available {
                    Text(includesJPEG ? "JPEGmini Pro was not found." : "JPEGmini Pro requires JPEGs.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let open = !collapsed.contains(title)
        return VStack(spacing: 0) {
            Button {
                if open { collapsed.insert(title) } else { collapsed.remove(title) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: open ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                        .font(.system(size: 9)).frame(width: 10).accessibilityHidden(true)
                    Text(title).fontWeight(.semibold)
                    Spacer()
                }
                .padding(.horizontal, 8).frame(height: 23).background(Color(white: 0.29))
                .overlay(alignment: .top) { Color.white.opacity(0.11).frame(height: 1) }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                VStack(alignment: .leading, spacing: 6) { content() }
                    .padding(.vertical, 7).padding(.horizontal, 10)
            }
        }.background(.black.opacity(0.10))
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 96, alignment: .trailing)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
