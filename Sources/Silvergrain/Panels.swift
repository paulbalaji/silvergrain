import SwiftUI
import Grain

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(.secondary)
    }
}

struct Sidebar: View {
    @Bindable var lib: Library
    @ViewState private var statistics = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                TextField("Search photos, tags…", text: $lib.filter.search).textFieldStyle(.plain).padding(6).background(Color.stage)
                if lib.develop {
                    Divider().padding(.vertical, 8)
                    PresetPanel(lib: lib)
                    if let photo = lib.active, let steps = lib.history[photo.id], !steps.isEmpty {
                        Divider().padding(.vertical, 6)
                        DisclosureGroup("History") {
                            ForEach(steps.indices, id: \.self) { i in
                                Button {
                                    lib.commit(photo, steps[i])
                                } label: {
                                    HStack {
                                        Text("Step \(steps.count - i)")
                                        Spacer()
                                        Text(steps[i].exposure, format: .number.precision(.fractionLength(2)))
                                        Text("EV")
                                    }.font(.caption).monospacedDigit()
                                }.buttonStyle(.plain)
                            }
                        }.help("Last 20 edits for this frame in this session")
                    }
                }
                SectionTitle("Library").padding(.top, 16)
                row(.all, "square.grid.2x2")
                row(.picks, "flag")
                row(.rejects, "xmark.circle")
                row(.duplicates, "square.on.square")
                Button { statistics = true } label: {
                    Label("Shooting statistics", systemImage: "chart.bar")
                        .font(.system(size: 12)).padding(.horizontal, 6).frame(height: 23)
                }.buttonStyle(.plain)
                .sheet(isPresented: $statistics) {
                    StatisticsSheet(photos: lib.visible, scope: lib.scope.title)
                }
                Divider().padding(.vertical, 9)
                HStack {
                    SectionTitle("Collections")
                    Spacer()
                    Menu {
                        Button("New from selection…") { lib.sheet = .album }
                        ForEach(lib.albums, id: \.self) { name in
                            Button("Add to \(name)") { lib.change { $0.albums.insert(name) } }
                        }
                    } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(lib.current == nil)
                }
                if lib.albums.isEmpty {
                    Text("Select photos and use + to create a collection.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(lib.albums, id: \.self) { name in
                    row(.album(name), "rectangle.stack")
                        .dropDestination(for: URL.self) { urls, _ in
                            lib.addToCollection(name, dropped: urls)
                        }
                        .contextMenu {
                            Button("Rename…") { lib.scope = .album(name); lib.sheet = .rename }
                            Button("Remove collection") { lib.replaceCollection(name, with: nil) }
                        }
                }
                Divider().padding(.vertical, 9)
                SmartCollections(lib: lib)
                Divider().padding(.vertical, 9)
                HStack {
                    SectionTitle("Filters")
                    Spacer()
                    Button("Clear") { lib.clearFilters() }.buttonStyle(.plain).font(.caption)
                }
                Picker("Rating", selection: $lib.filter.stars) {
                    Text(lib.filter.exact ? "Unrated" : "Any rating").tag(0)
                    ForEach(1...5, id: \.self) { Text(lib.filter.exact ? "\($0) ★" : "\($0) ★ and up").tag($0) }
                }.labelsHidden()
                Toggle("Exact rating", isOn: $lib.filter.exact).font(.caption)
                Picker("Credit", selection: $lib.filter.credit) {
                    Text("All photographers").tag("")
                    if !lib.filter.credit.isEmpty && !lib.credits.contains(lib.filter.credit) {
                        Text(lib.filter.credit).tag(lib.filter.credit)
                    }
                    ForEach(lib.credits, id: \.self) { Text($0) }
                }.labelsHidden()
                MetadataFilters(lib: lib).padding(.top, 4)
            }.padding(10).controlSize(.small)
        }
    }

    func row(_ scope: Scope, _ symbol: String) -> some View {
        Button { lib.scope = scope } label: {
            HStack {
                Image(systemName: symbol).frame(width: 18)
                Text(scope.title).lineLimit(1)
                Spacer()
            }.font(.system(size: 12)).padding(.horizontal, 6).frame(height: 23).contentShape(Rectangle())
                .background(lib.scope == scope ? Color(white: 0.21) : .clear)
                .foregroundStyle(lib.scope == scope ? Color.amber : .primary)
        }.buttonStyle(.plain)
    }
}

struct Inspector: View {
    @Bindable var lib: Library
    let photo: Photo

    private var edits: Edits { lib.previewPhoto(photo).edits }
    private var displayed: Photo {
        var item = lib.previewPhoto(photo)
        if lib.develop && lib.before { item.edits = Edits() }
        return item
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 5) {
                HStack {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) } label: { Image(systemName: "folder") }
                    Spacer()
                    Text("Histogram").font(.system(size: 14, weight: .medium))
                }
                Histogram(viewer: lib.viewer, photo: displayed).frame(height: 95)
                if !photo.settings.isEmpty {
                    Text(photo.settings).lineLimit(1).minimumScaleFactor(0.82).monospacedDigit()
                }
                if !lib.develop { rating }
            }.padding(9)
            if lib.develop {
                Divider()
                HStack(spacing: 23) {
                    Button { lib.cropTool = false; lib.sampling = false } label: { Image(systemName: "slider.horizontal.3") }
                    Button { lib.cropTool.toggle() } label: { Image(systemName: "crop").foregroundStyle(lib.cropTool ? Color.amber : .primary) }.help("Crop (R)")
                    Button { lib.sampling.toggle() } label: { Image(systemName: "eyedropper").foregroundStyle(lib.sampling ? Color.amber : .primary) }.help("White balance (W)")
                    Button { lib.clipping.toggle() } label: { Image(systemName: "exclamationmark.triangle").foregroundStyle(lib.clipping ? Color.amber : .primary) }.help("Clipping (J)")
                    Button { lib.before.toggle() } label: { Image(systemName: "eye").foregroundStyle(lib.before ? Color.amber : .primary) }.help("Original")
                }.font(.system(size: 15)).frame(height: 34)
                if lib.cropTool { crop }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                if lib.develop { adjustments }
                heading("Metadata")
                VStack(alignment: .leading, spacing: 6) {
                    detail("Camera", photo.camera)
                    detail("Body serial", photo.exif?.serial ?? "")
                    detail("Lens", photo.lens)
                    HStack(spacing: 6) {
                        field("Capture")
                        Button { lib.sheet = .time } label: {
                            HStack {
                                Text(photo.displayCapture.isEmpty ? "Adjust time…" : photo.displayCapture)
                                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                                    .foregroundStyle(photo.displayCapture == photo.capture ? Color.primary : .amber)
                                Image(systemName: "clock.arrow.circlepath")
                            }
                        }
                        .help(photo.capture.isEmpty ? "Adjust time for selection" : "Adjust time for selection. Original \(photo.capture)")
                    }
                    detail("Original", "\(photo.width) × \(photo.height)   \(photo.format)")
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        field("Credit")
                        Button { lib.sheet = .credit } label: {
                            HStack {
                                Text(photo.photographer.isEmpty ? "Set photographer" : photo.photographer)
                                Image(systemName: "pencil")
                            }
                        }.help("Edit photographer for selection")
                    }
                    let folder = photo.url.deletingLastPathComponent().path
                    HStack(spacing: 6) {
                        field("Folder")
                        Text(folder).lineLimit(1).truncationMode(.middle).help(folder).textSelection(.enabled)
                    }
                }.padding(11)
                heading("Analysis")
                VStack(alignment: .leading, spacing: 6) {
                    detail("Sharpness", photo.focus.formatted(.number.precision(.fractionLength(1))))
                        .help("Edge variance. Compare similar scenes at the same scale.")
                    detail("Subjects", photo.tags.joined(separator: ", "))
                    if lib.duplicates.contains(photo.digest) {
                        Label("Identical file in library", systemImage: "square.on.square").foregroundStyle(Color.amber)
                    }
                }.padding(11)
            }
            }
            if lib.develop {
                Divider()
                HStack {
                    Toggle("Auto Sync", isOn: $lib.autoSync).disabled(lib.selected.count < 2)
                    Spacer()
                    Button("Reset") { lib.commit(photo, Edits(), reset: true) }.disabled(edits == Edits())
                }.padding(.horizontal, 12).frame(height: 32)
            }
        }
        .font(.system(size: 11)).controlSize(.small).buttonStyle(.plain)
        .onChange(of: photo.id) { lib.draft = nil }
        .onDisappear { lib.draft = nil }
    }

    private var rating: some View {
        HStack(spacing: 5) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    lib.change { $0.rating = photo.rating == star ? 0 : star }
                } label: {
                    Image(systemName: star <= photo.rating ? "star.fill" : "star")
                        .foregroundStyle(star <= photo.rating ? Color.amber : .secondary)
                }
                .accessibilityLabel("Rate \(star) stars")
            }
            Spacer()
            Button { lib.change { $0.flag = photo.flag == .pick ? .none : .pick } } label: {
                Image(systemName: photo.flag == .pick ? "flag.fill" : "flag")
                    .foregroundStyle(photo.flag == .pick ? Color.amber : .secondary)
            }.help("Pick (P)")
            Button { lib.change { $0.flag = photo.flag == .reject ? .none : .reject } } label: {
                Image(systemName: photo.flag == .reject ? "xmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(photo.flag == .reject ? Color.red : .secondary)
            }.help("Reject (X)")
        }.font(.system(size: 13)).frame(height: 19)
    }

    private var adjustments: some View {
        VStack(spacing: 0) {
            section("Basic", open: true) { basic }
            section("Tone Curve") {
                CurvePanel(value: staged(\.curves, CurveEdits()), viewer: lib.viewer, photo: displayed)
            }
            section("Color Mixer") { MixerPanel(value: staged(\.colour, ColourEdits())) }
            section("Color Grading") { GradingPanel(value: staged(\.colour, ColourEdits())) }
            section("Detail") { DetailPanel(value: staged(\.finishing, FinishingEdits())) }
            section("Lens Corrections") {
                if photo.correctable { Toggle("Enable profile corrections", isOn: setting(\.lens)) }
                else { Text("No adjustable camera profile").foregroundStyle(.secondary) }
                LensPanel(value: staged(\.finishing, FinishingEdits()))
            }
            section("Transform") { TransformPanel(value: staged(\.finishing, FinishingEdits())) }
            section("Effects") { EffectsPanel(value: staged(\.finishing, FinishingEdits())) }
            section("Calibration") { CalibrationPanel(value: staged(\.colour, ColourEdits())) }
        }
        .environment(\.finishEdit, { if let draft = lib.draft, draft.id == photo.id { commit(draft.edits) } })
    }

    private func section<Content: View>(_ label: String, open: Bool = false, @ViewBuilder content: @escaping () -> Content) -> some View {
        Fold(title: label, initiallyOpen: open, content: content)
    }

    private var basic: some View {
        let values = staged(\.basic, BasicEdits())
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 16) {
                Spacer()
                Button("Auto") { lib.autoAdjust(photo, whiteBalance: false) }
                Button("B&W") { lib.monochrome() }
                    .foregroundStyle(values.wrappedValue.profile == .mono ? Color.amber : .primary)
            }.padding(.vertical, 4)
            Divider().padding(.vertical, 4)
            Picker("Profile", selection: Binding(get: { values.wrappedValue.profile }, set: {
                values.wrappedValue.profile = $0
                commit(edits)
            })) {
                ForEach(Profile.allCases, id: \.self) { Text($0.rawValue) }
            }
            Divider().padding(.vertical, 5)
            HStack(spacing: 8) {
                Button {
                    lib.before = false
                    lib.sampling.toggle()
                } label: { Image(systemName: "eyedropper").font(.title2).foregroundStyle(lib.sampling ? Color.amber : .primary) }
                .help("Pick a neutral area (W)")
                Spacer()
                Menu("WB   " + (edits.warmth == 0 && (edits.tint ?? 0) == 0 ? "As Shot" : "Custom")) {
                    Button("As Shot") { lib.setBalance(photo, warmth: 0, tint: 0) }
                    Button("Auto") { lib.autoAdjust(photo, whiteBalance: true) }
                    Button("Daylight") { lib.setBalance(photo, warmth: -1000, tint: 0) }
                    Button("Cloudy") { lib.setBalance(photo, warmth: 500, tint: 0) }
                    Button("Tungsten") { lib.setBalance(photo, warmth: -3300, tint: 0) }
                }.fixedSize()
            }.padding(.vertical, 4)
            DevelopSlider("Temp", value: stage(\.temperature), range: 2000...10000, neutral: 6500, colors: [.blue,.yellow])
            DevelopSlider("Tint", value: stage(\.tintAmount), range: -150...150, colors: [.green,.purple])
            Divider().padding(.vertical, 5)
            Text("Tone").padding(.leading, 86).foregroundStyle(.secondary)
            DevelopSlider("Exposure", value: stage(\.exposure), range: -5...5, digits: 2)
            DevelopSlider("Contrast", value: stage(\.contrastAmount))
            DevelopSlider("Highlights", value: values.highlights)
            DevelopSlider("Shadows", value: values.shadows)
            DevelopSlider("Whites", value: values.whites)
            DevelopSlider("Blacks", value: values.blacks)
            Divider().padding(.vertical, 5)
            Text("Presence").padding(.leading, 86).foregroundStyle(.secondary)
            DevelopSlider("Texture", value: values.texture)
            DevelopSlider("Clarity", value: values.clarity)
            DevelopSlider("Dehaze", value: values.dehaze)
            Divider().padding(.vertical, 5)
            DevelopSlider("Vibrance", value: stage(\.vibranceAmount), colors: [.gray,.gray,.blue,.green,.orange,.red])
            DevelopSlider("Saturation", value: stage(\.saturationAmount), colors: [.gray,.gray,.blue,.green,.orange,.red])
        }
    }

    private var crop: some View {
        VStack {
            HStack(spacing: 6) {
                Picker("Crop", selection: setting(\.crop)) {
                    ForEach(Crop.allCases, id: \.self) { Text($0.rawValue) }
                }
                Button { rotate(3) } label: { Image(systemName: "rotate.left") }.help("Rotate left")
                Button { rotate(1) } label: { Image(systemName: "rotate.right") }.help("Rotate right")
            }
            if edits.crop != .original {
                DevelopSlider("Horizontal", value: stage(\.centerX), range: 0...1, neutral: 0.5, digits: 2)
                DevelopSlider("Vertical", value: stage(\.centerY), range: 0...1, neutral: 0.5, digits: 2)
            }
        }.padding(10).environment(\.finishEdit, { commit(edits) })
    }

    private func stage<T>(_ key: WritableKeyPath<Edits, T>) -> Binding<T> {
        Binding(get: { edits[keyPath: key] }, set: { value in
            var staged = lib.previewPhoto(photo)
            staged.edits[keyPath: key] = value
            lib.draft = staged
            lib.before = false
        })
    }

    private func staged<T: Equatable>(_ key: WritableKeyPath<Edits, T?>, _ neutral: T) -> Binding<T> {
        let binding = stage(key)
        return Binding(get: { binding.wrappedValue ?? neutral }, set: { binding.wrappedValue = $0 == neutral ? nil : $0 })
    }

    private func heading(_ title: String) -> some View {
        VStack(spacing: 0) {
            Divider()
            SectionTitle(title).padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 25, alignment: .leading)
                .background(Color.white.opacity(0.04))
            Divider()
        }
    }

    private func field(_ title: String) -> some View {
        Text(title).foregroundStyle(.secondary).frame(width: 61, alignment: .leading)
    }

    @ViewBuilder private func detail(_ title: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                field(title)
                Text(value).monospacedDigit().textSelection(.enabled)
            }
        }
    }

    private func setting<Value>(_ key: WritableKeyPath<Edits, Value>) -> Binding<Value> {
        Binding(get: { edits[keyPath: key] }, set: { value in
            var updated = edits
            updated[keyPath: key] = value
            commit(updated)
        })
    }

    private func rotate(_ turns: Int) {
        setting(\.turns).wrappedValue = (edits.turns + turns) % 4
    }

    private func commit(_ updated: Edits) {
        lib.draft = nil
        lib.before = false
        guard updated != photo.edits else { return }
        lib.commit(photo, updated)
    }
}

private extension Edits {
    var tintAmount: Double {
        get { tint ?? 0 }
        set { tint = newValue == 0 ? nil : newValue }
    }

    var vibranceAmount: Double {
        get { (vibrance ?? 0) * 100 }
        set { vibrance = newValue == 0 ? nil : newValue / 100 }
    }
    var temperature: Double {
        get { warmth + 6500 }
        set { warmth = newValue - 6500 }
    }
    var contrastAmount: Double {
        get { (contrast - 1) * 200 }
        set { contrast = 1 + newValue / 200 }
    }
    var saturationAmount: Double {
        get { (saturation - 1) * 100 }
        set { saturation = 1 + newValue / 100 }
    }
}

private struct Fold<Content: View>: View {
    let title: String
    @ViewState private var open: Bool
    let content: () -> Content

    init(title: String, initiallyOpen: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
        _open = State(initialValue: initiallyOpen)
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Spacer()
                    Text(title).font(.system(size: 14, weight: .medium))
                    Image(systemName: open ? "arrowtriangle.down.fill" : "arrowtriangle.left.fill").font(.caption)
                }.padding(.horizontal, 10).frame(height: 29).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                content().padding(11).frame(maxWidth: .infinity).background(Color(white: 0.235))
            }
        }
    }
}
