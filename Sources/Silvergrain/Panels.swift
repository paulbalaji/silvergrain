import SwiftUI
import Grain

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Color(white: 0.84))
            .shadow(color: .black.opacity(0.8), radius: 1, y: 1).lineLimit(1)
    }
}

struct Sidebar: View {
    @Bindable var lib: Library
    @ViewState private var addingToCollection = false
    @ViewState private var history = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                TextField("Search photos, tags…", text: $lib.filter.search).textFieldStyle(StudioFieldStyle())
                if lib.develop {
                    Divider().padding(.vertical, 8)
                    PresetPanel(lib: lib)
                    if let photo = lib.active, let steps = lib.history[photo.id], !steps.isEmpty {
                        Divider().padding(.vertical, 6)
                        Button { history.toggle() } label: {
                            HStack {
                                DisclosureMark(open: history)
                                SectionTitle("History")
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Last 20 edits for this frame in this session")
                        if history {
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
                        }
                    }
                }
                SectionTitle("Library").padding(.top, 16)
                review("Review new photos", count: lib.newPhotos.count, action: lib.reviewNewPhotos)
                review("Possible moves", count: lib.possibleMoves.count, action: lib.reviewMoves)
                row(.all, "square.grid.2x2")
                row(.picks, "flag")
                row(.rejects, "xmark.circle")
                row(.duplicates, "square.on.square")
                if lib.unavailableCount > 0 || lib.scope == .unavailable {
                    row(.unavailable, "exclamationmark.triangle")
                }
                Button { lib.sheet = .statistics } label: {
                    Label("Shooting statistics", systemImage: "chart.bar")
                        .font(.system(size: 12)).padding(.horizontal, 6).frame(height: 23)
                }.buttonStyle(.plain)
                Divider().padding(.vertical, 9)
                FolderPanel(lib: lib)
                Divider().padding(.vertical, 9)
                HStack {
                    SectionTitle("Collections")
                    Spacer()
                    Button { addingToCollection = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.plain).disabled(lib.current == nil).help("Add selection to collection")
                        .popover(isPresented: $addingToCollection) {
                            VStack(alignment: .leading, spacing: 0) {
                                Button("New from selection…") {
                                    addingToCollection = false
                                    lib.sheet = .album
                                }
                                if !lib.albums.isEmpty {
                                    Divider()
                                    ScrollView {
                                        LazyVStack(spacing: 0) {
                                            ForEach(lib.albums, id: \.self) { name in
                                                Button("Add to \(name)") {
                                                    addingToCollection = false
                                                    lib.change { $0.albums.insert(name) }
                                                }.lineLimit(1).truncationMode(.middle).help(name)
                                            }
                                        }
                                    }.frame(height: CGFloat(min(10, lib.albums.count)) * 24)
                                }
                            }.buttonStyle(StudioMenuRowStyle()).frame(width: 230).padding(.vertical, 4)
                        }
                }
                if lib.albums.isEmpty {
                    Text("Select photos and use + to create a collection.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(lib.albums, id: \.self) { name in
                    row(.album(name), "rectangle.stack")
                        .dropDestination(for: CollectionItem.self) { items, _ in
                            lib.addToCollection(name, dropped: items)
                        }
                        .contextMenu {
                            Button("Rename…") { lib.scope = .album(name); lib.sheet = .rename }
                            Button("Remove collection") { lib.replaceCollection(name, with: nil) }
                        }
                }
                if !lib.trackedFolders.isEmpty {
                    Divider().padding(.vertical, 9)
                    TrackedFolders(lib: lib)
                }
                Divider().padding(.vertical, 9)
                SmartCollections(lib: lib)
                Divider().padding(.vertical, 9)
                HStack {
                    SectionTitle("Filters")
                    Spacer()
                    Button("Clear") { lib.clearFilters() }.buttonStyle(.plain).font(.caption)
                }
                StudioPicker("Rating", selection: $lib.filter.stars, options: Array(0...5)) { rating in
                    if rating == 0 { return lib.filter.exact ? "Unrated" : "Any rating" }
                    return lib.filter.exact ? "\(rating) ★" : "\(rating) ★ and up"
                }
                Toggle("Exact rating", isOn: $lib.filter.exact).toggleStyle(StudioToggleStyle()).padding(.vertical, 2)
                StudioPicker("Credit", selection: $lib.filter.credit, options: [""] + lib.credits) {
                    $0.isEmpty ? "All photographers" : $0
                }
                MetadataFilters(lib: lib).padding(.top, 4)
            }.padding(10).controlSize(.small).font(.system(size: 11.5))
        }.clipped()
    }

    func row(_ scope: Scope, _ symbol: String) -> some View {
        let hint = scope == .unavailable
            ? "Offline, changed or unreadable originals, including virtual copies. Select photos and use File → Find Originals…"
            : scope.title
        return Button { lib.scope = scope } label: {
            HStack {
                Image(systemName: symbol).frame(width: 18)
                Text(scope.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if scope == .unavailable {
                    Text(String(lib.unavailableCount) + (lib.checkingOriginals ? "…" : ""))
                        .font(.system(size: 11)).monospacedDigit().fixedSize()
                        .accessibilityLabel(photoCountLabel(lib.unavailableCount) + (lib.checkingOriginals ? ", checking originals" : ""))
                }
            }.font(.system(size: 12)).padding(.horizontal, 6).frame(height: 23).contentShape(Rectangle())
                .background(lib.scope == scope ? Color(white: 0.36) : .clear)
                .foregroundStyle(lib.scope == scope ? Color.white : Color(white: 0.8))
        }.buttonStyle(.plain).help(hint)
    }
    @ViewBuilder private func review(_ title: String, count: Int, action: @escaping () -> Void) -> some View {
        if count > 0 {
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(title).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(String(count)).monospacedDigit().fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 9))
                }
                .font(.system(size: 11.5)).padding(.horizontal, 6).frame(height: 23)
                .background(Color.white.opacity(0.08)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!lib.canUpdateOriginals || lib.scanningFolders).accessibilityLabel("\(title), \(count)")
        }
    }
}

private struct TrackedFolders: View {
    let lib: Library

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                SectionTitle("Tracked folders")
                Spacer(minLength: 0)
                if lib.scanningFolders {
                    Button("Stop", action: lib.stopFolderScan)
                        .help("Stop scanning tracked folders").accessibilityLabel("Stop scanning tracked folders")
                } else {
                    Button(action: lib.scanFolders) {
                        Image(systemName: "arrow.clockwise").frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .help("Rescan tracked folders").accessibilityLabel("Rescan tracked folders")
                    .disabled(!lib.canUpdateOriginals)
                }
            }
            ForEach(lib.trackedFolders, id: \.self) { url in
                let offline = lib.offlineFolders.contains(url)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: offline ? "externaldrive.badge.xmark" : "folder").frame(width: 16)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if offline { Text("Offline").foregroundStyle(.orange).font(.caption).fixedSize() }
                    }
                    .frame(height: 22).accessibilityElement(children: .ignore)
                    .accessibilityLabel(offline ? "Offline folder, " + url.path : url.path)
                    if offline {
                        Button("Locate Folder…") { lib.locateFolder(url) }
                            .font(.caption).padding(.leading, 22).frame(height: 19)
                            .accessibilityLabel("Locate folder, " + url.path)
                            .disabled(!lib.canUpdateOriginals || lib.scanningFolders)
                    }
                }
                .padding(.horizontal, 5).contentShape(Rectangle()).help(url.path)
                .contextMenu {
                    Button("Locate Folder…") { lib.locateFolder(url) }
                        .disabled(!lib.canUpdateOriginals || lib.scanningFolders)
                    Button("Rescan Tracked Folders", action: lib.scanFolders)
                        .disabled(!lib.canUpdateOriginals || lib.scanningFolders)
                    Button("Stop Tracking") { lib.stopTracking(url) }
                        .disabled(!lib.canUpdateOriginals)
                }
            }
            if lib.scanningFolders {
                Text("Scanning folders…").font(.caption).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain).font(.system(size: 12))
    }
}

extension Library {
    func chooseTrackedFolder() {
        guard canUpdateOriginals, !scanningFolders else { return }
        let panel = NSOpenPanel()
        panel.title = "Track Folder"
        panel.prompt = "Track"
        panel.message = "Choose a local folder. Review new photos and possible moves before updating the catalogue."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if panel.runModal() == .OK, let url = panel.url { trackFolder(url) }
    }
}

private struct InspectorLayoutKey: EnvironmentKey {
    static let defaultValue = WorkspaceLayout.Inspector(size: .zero, cropping: false)
}

extension EnvironmentValues {
    var inspectorLayout: WorkspaceLayout.Inspector {
        get { self[InspectorLayoutKey.self] }
        set { self[InspectorLayoutKey.self] = newValue }
    }
}

struct Inspector: View {
    @ViewState private var panelWidth: CGFloat = 0
    @Bindable var lib: Library
    let photo: Photo

    private var edits: Edits { lib.previewPhoto(photo).edits }
    private var displayed: Photo {
        var item = lib.cropPreview(photo)
        if lib.develop && lib.before { item.edits = Edits() }
        return item
    }

    var body: some View {
        GeometryReader { geometry in
            inspector(size: geometry.size)
        }.clipped()
    }

    private func inspector(size: CGSize) -> some View {
        let layout = WorkspaceLayout.Inspector(size: size, cropping: lib.cropTool, panelWidth: panelWidth)
        return VStack(spacing: 0) {
            histogram(layout)
            if lib.develop {
                PanelRule()
                HStack(spacing: 0) {
                    tool("slider.horizontal.3", "Edit", !lib.cropTool && !lib.sampling) {
                        lib.endTools()
                    }
                    tool("crop", "Crop (R)", lib.cropTool) { lib.send(.crop) }
                    tool("eyedropper", "White balance (W)", lib.sampling) { lib.send(.balance) }
                    tool("exclamationmark.triangle", "Clipping (J)", lib.clipping) { lib.send(.clipping) }
                    tool("eye", "Original", lib.before) { lib.send(.before) }
                }
                .padding(.horizontal, 12).frame(height: layout.toolbox).background(Color(white: 0.245))
                if lib.cropTool { crop }
            }
            PanelRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                if lib.develop { adjustments(layout) }
                heading("Metadata")
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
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
                                    .foregroundStyle(photo.displayCapture == photo.capture ? Color.primary : .selectionInk)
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
                                    .lineLimit(1).truncationMode(.middle)
                                Image(systemName: "pencil")
                            }
                        }.help(photo.photographer.isEmpty ? "Edit photographer for selection" : "Edit photographer · \(photo.photographer)")
                    }
                    let folder = photo.url.deletingLastPathComponent().path
                    HStack(spacing: 6) {
                        field("Folder")
                        Text(folder).lineLimit(1).truncationMode(.middle).help(folder).textSelection(.enabled)
                    }
                }.padding(layout.panelInset).panelSurface()
                heading("Analysis")
                VStack(alignment: .leading, spacing: 6) {
                    detail("Sharpness", photo.focus.formatted(.number.precision(.fractionLength(1))))
                        .help("Estimated from edge contrast. Compare similar scenes at the same scale.")
                    detail("Subjects", photo.tags.joined(separator: ", "))
                    if lib.isDuplicate(photo) {
                        Label("Identical file in library", systemImage: "square.on.square").foregroundStyle(Color.selectionInk)
                    }
                }.padding(layout.panelInset).panelSurface()
                }
                .padding(.leading, layout.leading).padding(.trailing, layout.trailing).padding(.bottom, 7)
            }
            if lib.develop {
                PanelRule()
                HStack(spacing: 5) {
                    if lib.selected.count > 1 {
                        Button {
                            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                                lib.autoSync.toggle()
                            } else {
                                lib.beginSettings(.syncSettings)
                            }
                        } label: { Text("Sync…").frame(maxWidth: .infinity) }
                        .help("Sync selected settings (⇧⌘S). Command-click to toggle Auto Sync.")
                        Toggle("Auto Sync", isOn: $lib.autoSync)
                            .fixedSize().padding(.horizontal, 6).frame(height: 26)
                            .background(Color(white: lib.autoSync ? 0.42 : 0.21)).border(.black.opacity(0.75))
                            .help("Apply each adjustment to all selected photos (⌥⇧⌘A to enable)")
                    } else {
                        let previous = lib.previousPhoto
                        Button { lib.applyPrevious() } label: { Text("Previous").frame(maxWidth: .infinity) }
                            .disabled(previous == nil)
                            .help(previous.map { "Apply all settings from \($0.name), including crop (⌥⌘V)" } ?? "View another photo in Develop first")
                    }
                    Button { lib.commit(photo, Edits(), reset: true) } label: {
                        Text("Reset").frame(maxWidth: .infinity)
                    }.disabled(edits == Edits())
                }
                .buttonStyle(ClassicActionStyle()).padding(.horizontal, 10).frame(height: layout.footer)
            }
        }
        .font(.system(size: 11.5)).controlSize(.small).buttonStyle(.plain)
        .toggleStyle(StudioToggleStyle())
        .environment(\.inspectorLayout, layout)
        .foregroundStyle(Color(white: 0.86)).background(Color(white: 0.193))
        .onChange(of: photo.id) { lib.draft = nil }
        .onDisappear { lib.draft = nil }
    }

    @ViewState private var histogramOpen = true

    private func histogram(_ layout: WorkspaceLayout.Inspector) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Button { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) } label: {
                    Image(systemName: "folder")
                }.help("Show original in Finder")
                Button { histogramOpen.toggle() } label: {
                    HStack(spacing: 9) {
                        Spacer()
                        Text("Histogram").font(.system(size: 14))
                        DisclosureMark(open: histogramOpen)
                    }.contentShape(Rectangle())
                }
            }.frame(height: 28).foregroundStyle(Color(white: 0.75))
            if histogramOpen {
                Histogram(lib: lib, photo: displayed).frame(height: layout.histogram).border(.black)
                // Keep the same slider under the pointer when the next frame lacks EXIF.
                Text(photo.settings).lineLimit(1).minimumScaleFactor(0.8).monospacedDigit().frame(height: 22)
                    .accessibilityHidden(photo.settings.isEmpty).help(photo.settings)
            }
            if !lib.develop { rating.padding(.top, 6) }
        }.padding(.leading, layout.leading).padding(.trailing, layout.trailing).padding(.bottom, 6)
    }

    private func tool(_ icon: String, _ title: String, _ active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16)).frame(maxWidth: .infinity).frame(height: 27)
                .contentShape(Rectangle())
                .foregroundStyle(active ? Color.white : Color(white: 0.66))
                .overlay(alignment: .bottom) { if active { Circle().fill(.white).frame(width: 3) } }
                .shadow(color: .black.opacity(0.6), radius: 1, y: 1)
        }.help(title).accessibilityLabel(title)
    }

    private var rating: some View {
        HStack(spacing: 5) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    lib.mark { $0.rating = photo.rating == star ? 0 : star }
                } label: {
                    Image(systemName: star <= photo.rating ? "star.fill" : "star")
                        .foregroundStyle(star <= photo.rating ? Color.selectionInk : .secondary)
                }
                .accessibilityLabel("Rate \(star) stars")
            }
            Spacer()
            Button { lib.mark { $0.flag = photo.flag == .pick ? .none : .pick } } label: {
                Image(systemName: photo.flag == .pick ? "flag.fill" : "flag")
                    .foregroundStyle(photo.flag == .pick ? Color.selectionInk : .secondary)
            }.help("Pick (P)")
            Button { lib.mark { $0.flag = photo.flag == .reject ? .none : .reject } } label: {
                Image(systemName: photo.flag == .reject ? "xmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(photo.flag == .reject ? Color.red : .secondary)
            }.help("Reject (X)")
        }.font(.system(size: 13)).frame(height: 19)
    }

    private func adjustments(_ layout: WorkspaceLayout.Inspector) -> some View {
        VStack(spacing: 0) {
            section("Basic", open: true) { basic(inset: layout.panelInset) }
            section("Tone Curve") {
                CurvePanel(value: staged(\.curves, CurveEdits()), lib: lib, photo: displayed)
            }
            let monochrome = edits.profile == .mono
            section(monochrome ? EditGroup.grayMixer.title : EditGroup.mixer.title) {
                MixerPanel(value: colourEdits, monochrome: monochrome)
            }
            section("Colour Grading") { GradingPanel(value: colourEdits) }
            section("Detail") {
                DetailPanel(value: staged(\.finishing, FinishingEdits()), lib: lib, photo: displayed)
            }
            section("Lens Corrections") {
                LensPanel(value: staged(\.finishing, FinishingEdits()), lens: setting(\.lens), photo: photo)
            }
            section("Transform") { TransformPanel(value: staged(\.finishing, FinishingEdits())) }
            section("Effects") { EffectsPanel(value: staged(\.finishing, FinishingEdits())) }
            section("Calibration") { CalibrationPanel(value: colourEdits) }
        }
        .environment(\.finishEdit, { if let draft = lib.draft, draft.id == photo.id { commit(draft.edits) } })
    }

    private func section<Content: View>(_ label: String, open: Bool = false, @ViewBuilder content: @escaping () -> Content) -> some View {
        Fold(title: label, initiallyOpen: open, lib: lib, photo: photo) {
            content().adjustmentGroup(label)
        }
    }

    private func basic(inset: CGFloat) -> some View {
        let values = staged(\.basic, BasicEdits())
        let rainbow: [Color] = [.gray, .gray, .blue, .green, .orange, .red]
        let rule = PanelRule().padding(.horizontal, -inset)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Spacer()
                Button("Auto") { lib.autoAdjust(photo, whiteBalance: false) }
                Button("B&W") { lib.monochrome() }
                    .foregroundStyle(values.wrappedValue.profile == .mono ? .white : Color(white: 0.87))
            }.buttonStyle(DevelopPill()).frame(height: 26)
            rule
            HStack(spacing: 18) {
                Text("Profile").foregroundStyle(Color(white: 0.76))
                StudioPicker("Profile", selection: setting(\.profile), options: Profile.allCases, inline: .leading) { $0.rawValue }
                    .foregroundStyle(Color(white: 0.88))
            }.frame(height: 39)
            rule
            HStack(spacing: 7) {
                Button {
                    lib.before = false
                    lib.send(.balance)
                } label: {
                    Image(systemName: "eyedropper").font(.system(size: 23, weight: .light))
                        .foregroundStyle(lib.sampling ? .white : Color(white: 0.8))
                        .shadow(color: .black, radius: 1, y: 1)
                        .frame(width: 31, height: 31).background(.black.opacity(0.12), in: Circle())
                }.help("Pick a neutral area (W)")
                Text("WB").foregroundStyle(Color(white: 0.76)).frame(width: 48, alignment: .trailing)
                StudioPicker("White balance", selection: whiteBalance,
                             options: ["As Shot", "Auto", "Daylight", "Cloudy", "Tungsten"], inline: .trailing) { $0 }
                    .padding(.trailing, 28)
            }.frame(height: 36)
                .overlay(alignment: .bottom) {
                    PanelRule(soft: true).padding(.leading, SliderScale.row.label_width + SliderScale.row.gap)
                        .padding(.trailing, 28).padding(.bottom, 4)
                }
            DevelopSlider("Temp", value: stage(\.temperature), range: 2000...10000, neutral: 6500, colors: [.blue, .yellow])
            DevelopSlider("Tint", value: stage(\.tintAmount), range: -150...150, colors: [.green, .purple])
            rule.padding(.top, 4)
            groupTitle("Tone", .tone)
            DevelopSlider("Exposure", value: stage(\.exposure), range: -5...5, digits: 2)
            DevelopSlider("Contrast", value: stage(\.contrastAmount))
            PanelRule(soft: true).padding(.vertical, 3)
            DevelopSlider("Highlights", value: values.highlights)
            DevelopSlider("Shadows", value: values.shadows)
            DevelopSlider("Whites", value: values.whites)
            DevelopSlider("Blacks", value: values.blacks)
            rule.padding(.top, 4)
            groupTitle("Presence", .presence)
            DevelopSlider("Texture", value: values.texture)
            DevelopSlider("Clarity", value: values.clarity)
            DevelopSlider("Dehaze", value: values.dehaze)
            if values.wrappedValue.profile != .mono {
                PanelRule(soft: true).padding(.vertical, 5)
                DevelopSlider("Vibrance", value: stage(\.vibranceAmount), colors: rainbow)
                DevelopSlider("Saturation", value: stage(\.saturationAmount), colors: rainbow)
            }
        }
        .environment(\.basicWidth, max(1, panelWidth - 2 * inset))
    }

    private func groupTitle(_ title: String, _ group: BasicGroup) -> some View {
        let action = "Reset " + title
        let row = SliderScale.row
        return Group {
            if #available(macOS 15, *) {
                Text(title).modifierKeyAlternate(.option) { Text(action).foregroundStyle(.white) }
            } else {
                Text(title)
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(Color(white: 0.76))
        .shadow(color: .black.opacity(0.75), radius: 1, y: 1)
        .padding(.top, 8).padding(.bottom, 2)
        .contentShape(Rectangle())
        .gesture(TapGesture().modifiers(.option).onEnded { reset(group) })
        .accessibilityAddTraits(.isHeader)
        .accessibilityAction(named: Text(action)) { reset(group) }
        .help("Option-click to reset \(title)")
        .padding(.leading, row.label_width + row.gap)
    }

    private func reset(_ group: BasicGroup) {
        if WorkspaceKeys.finishEntry() { lib.resetBasic(group) }
    }

    private var whiteBalance: Binding<String> {
        Binding(get: {
            guard let current = lib.active else { return "As Shot" }
            let currentEdits = lib.previewPhoto(current).edits
            guard currentEdits.tintAmount == 0 else { return "Custom" }
            switch currentEdits.warmth {
            case 0: return "As Shot"
            case -1000: return "Daylight"
            case 500: return "Cloudy"
            case -3300: return "Tungsten"
            default: return "Custom"
            }
        }, set: { choice in
            guard let current = lib.active else { return }
            switch choice {
            case "As Shot": lib.setBalance(current, warmth: 0, tint: 0)
            case "Auto": lib.autoAdjust(current, whiteBalance: true)
            case "Daylight": lib.setBalance(current, warmth: -1000, tint: 0)
            case "Cloudy": lib.setBalance(current, warmth: 500, tint: 0)
            case "Tungsten": lib.setBalance(current, warmth: -3300, tint: 0)
            default: break
            }
        })
    }

    private var crop: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Text("Aspect")
                StudioPicker("Crop aspect", selection: $lib.cropEdits.nativeCrop, options: Crop.allCases.map(Optional.some)) {
                    $0?.rawValue ?? "Replace crop…"
                }
                cropButton("arrow.left.arrow.right", "Swap aspect (X)") { lib.swapCropAspect() }
                    .disabled(!lib.canSwapCropAspect)
            }
            if let framing = lib.cropEdits.framing {
                HStack(spacing: 5) {
                    Text("Imported crop")
                    if framing.angle != 0 {
                        Text(String(format: "%+.2f°", framing.angle)).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    Button("Reset crop") { lib.cropEdits.nativeCrop = .original }
                        .buttonStyle(StudioButtonStyle()).help("Remove imported crop and straightening")
                }.lineLimit(1).minimumScaleFactor(0.85).padding(.top, 3)
            } else if lib.cropEdits.crop != .original {
                DevelopSlider("Horizontal", value: $lib.cropEdits.centerX, range: 0...1, neutral: 0.5, digits: 2)
                DevelopSlider("Vertical", value: $lib.cropEdits.centerY, range: 0...1, neutral: 0.5, digits: 2)
            }
            HStack(spacing: 6) {
                cropButton("rotate.left", "Rotate left") { rotate(3) }
                cropButton("rotate.right", "Rotate right") { rotate(1) }
                Spacer(minLength: 0)
                Button("Cancel") { lib.cancelCrop() }.help("Cancel crop (Esc)")
                Button("Done") { lib.acceptCrop() }.buttonStyle(StudioButtonStyle(primary: true))
                    .help("Apply crop (Return)")
            }
            .buttonStyle(StudioButtonStyle()).padding(.top, 3)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .adjustmentGroup("Crop")
    }

    private func cropButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    var colourEdits: Binding<ColourEdits> { staged(\.colour, ColourEdits()) }

    private func stage<T>(_ key: WritableKeyPath<Edits, T>) -> Binding<T> {
        // A keyboard adjustment can outlive this view's photo or its latest render.
        Binding(get: { [lib] in
            guard let current = lib.active else { return Edits()[keyPath: key] }
            return lib.previewPhoto(current).edits[keyPath: key]
        }, set: { [lib] value in
            guard let current = lib.active else { return }
            var staged = lib.previewPhoto(current)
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
        Text(title).font(.system(size: 14)).foregroundStyle(Color(white: 0.76))
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .trailing)
    }

    private func field(_ title: String) -> some View {
        Text(title).foregroundStyle(.secondary).frame(width: 61, alignment: .leading)
    }

    @ViewBuilder private func detail(_ title: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                field(title)
                Text(value).monospacedDigit().textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func setting<Value>(_ key: WritableKeyPath<Edits, Value>) -> Binding<Value> {
        Binding(get: { [lib] in
            guard let current = lib.active else { return Edits()[keyPath: key] }
            return lib.previewPhoto(current).edits[keyPath: key]
        }, set: { [lib] value in
            guard let current = lib.active else { return }
            var updated = lib.previewPhoto(current).edits
            updated[keyPath: key] = value
            lib.commit(current, updated)
        })
    }

    private func rotate(_ turns: Int) {
        lib.cropEdits.turns = (lib.cropEdits.turns + turns) % 4
    }

    private func commit(_ updated: Edits) {
        lib.draft = nil
        lib.before = false
        guard updated != photo.edits else { return }
        lib.commit(photo, updated)
    }
}

private extension Edits {
    // Imported framing is shown until an explicit aspect choice replaces it.
    var nativeCrop: Crop? {
        get { framing == nil ? crop : nil }
        set {
            guard let newValue else { return }
            if framing != nil || newValue == .original {
                centerX = 0.5
                centerY = 0.5
            }
            framing = nil
            crop = newValue
        }
    }

    var profile: Profile {
        get { basic?.profile ?? .standard }
        set {
            var settings = basic ?? BasicEdits()
            settings.profile = newValue
            basic = settings == BasicEdits() ? nil : settings
        }
    }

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

struct PanelRule: View {
    var soft = false
    var body: some View {
        Rectangle().fill(.black.opacity(soft ? 0.19 : 0.85)).frame(height: 1)
            .shadow(color: .white.opacity(0.15), radius: 0, y: 0.5)
    }
}

struct PanelTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).foregroundStyle(Color(white: 0.76)).font(.system(size: 11.5))
            .shadow(color: .black.opacity(0.75), radius: 1, y: 1)
            .padding(.leading, 67).padding(.top, 9).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DisclosureMark: View {
    let open: Bool
    var body: some View {
        Image(systemName: open ? "arrowtriangle.down.fill" : "arrowtriangle.left.fill")
            .font(.system(size: 10)).foregroundStyle(Color(white: 0.73))
            .shadow(color: .black, radius: 0.6, y: 0.5)
    }
}

private struct DevelopPill: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11.5))
            .shadow(color: .black.opacity(0.7), radius: 1, y: 1)
            .frame(minWidth: 47, minHeight: 19)
            .background(.black.opacity(configuration.isPressed ? 0.28 : 0.11), in: Capsule())
    }
}

private extension View {
    func panelSurface() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 80.0 / 255))
            .overlay(Rectangle().strokeBorder(Color.black.opacity(0.92), lineWidth: 1)
                .shadow(color: .black.opacity(0.36), radius: 1, y: 1).allowsHitTesting(false))
    }
}

private struct Fold<Content: View>: View {
    @Environment(\.inspectorLayout) private var layout
    let title: String
    let lib: Library
    let photo: Photo
    @ViewState private var open: Bool
    @GestureState private var peeking = false
    let content: () -> Content

    init(title: String, initiallyOpen: Bool, lib: Library, photo: Photo, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.lib = lib
        self.photo = photo
        self.content = content
        _open = State(initialValue: initiallyOpen)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: peeking ? "eye.slash.fill" : "eye.fill")
                    .font(.system(size: 11)).frame(width: 17, height: 24)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).updating($peeking) { _, pressed, _ in pressed = true })
                    .help("Hold to preview without \(title)")
                    .onChange(of: peeking) {
                        if peeking && lib.draft == nil && !lib.before {
                            var preview = photo
                            preview.edits = bypassed
                            lib.draft = preview
                        } else if !peeking && lib.draft?.id == photo.id && lib.draft?.edits == bypassed {
                            lib.draft = nil
                        }
                    }
                Button { open.toggle() } label: {
                    HStack(spacing: 9) {
                        Spacer()
                        Text(title).font(.system(size: 14.5))
                        DisclosureMark(open: open)
                    }.padding(.trailing, 5).frame(height: 27).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .foregroundStyle(Color(white: 0.73)).shadow(color: .black.opacity(0.5), radius: 1, y: 1)
            if open {
                content().padding(.horizontal, layout.panelInset).padding(.vertical, 6).panelSurface()
            } else {
                Rectangle().fill(.black.opacity(0.83)).frame(height: 1)
            }
        }
    }

    private var bypassed: Edits {
        var edits = photo.edits
        switch title {
        case "Basic":
            edits.basic = nil
            edits.exposure = 0
            edits.warmth = 0
            edits.tint = nil
            edits.contrast = 1
            edits.vibrance = nil
            edits.saturation = 1
        case "Tone Curve": edits.curves = nil
        case EditGroup.mixer.title: edits.apply(Edits(), groups: [.mixer])
        case EditGroup.grayMixer.title: edits.apply(Edits(), groups: [.grayMixer])
        case "Colour Grading": edits.colour?.grading = [:]
        case "Calibration":
            edits.colour?.primaries = [:]
            edits.colour?.shadowTint = 0
        case "Detail":
            edits.finishing?.sharpen = 0
            edits.finishing?.luminance = 0
            edits.finishing?.chroma = 0
        case "Lens Corrections":
            edits.lens = false
            edits.finishing?.distortion = 0
            edits.finishing?.lensAmount = 0
        case "Transform":
            edits.finishing?.vertical = 0
            edits.finishing?.horizontal = 0
            edits.finishing?.rotation = 0
            edits.finishing?.aspect = 0
            edits.finishing?.scale = 100
            edits.finishing?.offsetX = 0
            edits.finishing?.offsetY = 0
        case "Effects":
            edits.finishing?.amount = 0
            edits.finishing?.grain = 0
        default: break
        }
        return edits
    }
}
