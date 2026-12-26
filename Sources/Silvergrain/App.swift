import SwiftUI
import Grain
import GrainZig

func photoCountLabel(_ count: Int) -> String {
    count == 1 ? "1 photo" : "\(count) photos"
}

extension Color {
    static let selectionInk = Color(white: 0.93)
    static let panel = Color(white: 0.17)
    static let stage = Color(white: 0.074)
}

@_cdecl("sg_macos_run")
@MainActor public func runMacHost() { Silvergrain.main() }

struct Silvergrain: App {
    @ViewState private var projects = Projects()
    @AppStorage("canvasShade") private var canvasShade = 2
    private var library: Library? { projects.library }
    private var initialSize: CGSize {
        guard let screen = NSScreen.main else { return WorkspaceLayout.defaultSize }
        let content = NSWindow.contentRect(forFrameRect: screen.visibleFrame, styleMask: .titled)
        return WorkspaceLayout.initialSize(available: content.size)
    }

    var body: some Scene {
        let size = initialSize
        Window("Silvergrain", id: "main") {
            Group {
                if let library {
                    Workspace(lib: library, projects: projects, canvasShade: $canvasShade)
                        .modifier(CardMonitor(lib: library))
                        .onAppear { library.loadPresets() }
                        .id(ObjectIdentifier(library))
                }
                else { ContentUnavailableView("Catalogue unavailable", systemImage: "externaldrive.badge.xmark",
                                               description: Text(projects.startupError ?? "")) }
            }
            .onOpenURL { projects.open($0) }
            .frame(minWidth: WorkspaceLayout.minimum.width, minHeight: WorkspaceLayout.minimum.height)
            .preferredColorScheme(.dark).tint(.gray)
            .onAppear {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .defaultSize(width: size.width, height: size.height)
        .commands {
            CommandGroup(replacing: .newItem) {
                ProjectActions(projects: projects).disabled(projects.busy)
                Divider()
                Button("Import…") { library?.sheet = .ingest }.keyboardShortcut("i")
                    .disabled(library?.job != nil || library?.presenting == true)
                Button("Export…") { library?.sheet = .export }.keyboardShortcut("e")
                    .disabled(library?.job != nil || library?.presenting == true || library?.current == nil)
                Button("Export Unedited ProRAW TIFF…") { library?.exportUneditedProRAW() }
                    .disabled(projects.busy || library?.proRAWSelection == nil)
                Menu(library?.profileExportTitle ?? "Export Profile TIFF") {
                    ForEach(library?.profileSelection?.exportProfiles ?? [], id: \.self) { profile in
                        Button("\(profile.rawValue)…") { library?.exportProfileTIFF(profile) }
                    }
                }
                .disabled(projects.busy || library?.profileSelection == nil)
            }
            CommandMenu("Settings") {
                Button("Copy Settings…") { library?.beginSettings(.copySettings) }
                    .disabled(projects.busy || library?.current == nil)
                Button("Paste Settings") { library?.paste() }
                    .disabled(projects.busy || library?.current == nil || library?.copied == nil)
                Button("Paste Settings from Previous") { library?.applyPrevious() }
                    .disabled(projects.busy || library?.develop != true || library?.selected.count != 1 ||
                              library?.previousPhoto == nil)
                Divider()
                Button("Sync Settings…") { library?.beginSettings(.syncSettings) }
                    .disabled(projects.busy || library?.canSync != true)
                Button("Match Total Exposures") { library?.matchTotalExposures() }
                    .keyboardShortcut("m", modifiers: [.option, .shift, .command])
                    .disabled(projects.busy || library?.hasRecipients != true)
            }
        }
    }
}

// Capture only the workspace. Preset discovery, volume monitoring and project
// restoration belong to the live window and never run for documentation.
@MainActor package func previewWorkspace(catalogue: Catalogue, develop: Bool) throws -> some View {
    let library = try Library(catalogue: catalogue)
    library.thumbnail = 182
    if develop { library.send(.develop) }
    else if let root = library.folderRows.first, root.hasChildren {
        library.toggleFolder(root.path)
        library.scope = .folder(root.path)
    }
    return Workspace(lib: library, projects: Projects(library: library), canvasShade: .constant(2)).tint(.gray)
}

struct Workspace: View {
    @Bindable var lib: Library
    let projects: Projects
    @Binding var canvasShade: Int
    @Environment(\.undoManager) private var undo
    @FocusState private var browsing: Bool
    private var state: sg_workspace { lib.workspace }
    @ViewState private var secondary = SecondaryPreview()
    @ViewState private var selectedAdjustment: AdjustmentTarget?

    private var adjustment: AdjustmentTarget? { selectedAdjustment?.available(in: lib) }

    func module(_ title: String, develop: Bool, height: CGFloat) -> some View {
        let active = lib.develop == develop
        return Button { lib.send(develop ? .develop : .grid); browsing = true } label: {
            Text(title).font(.system(size: 17, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .secondary)
                .padding(.horizontal, 13).frame(height: height)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(develop && lib.current == nil)
    }

    private var single: Bool { lib.develop || lib.loupe }
    private static let shades = ["White", "Light Grey", "Medium Grey", "Dark Grey", "Darker Grey", "Black"]
    private var shade: Int32 { sg_canvas_shade(Int32(clamping: canvasShade)) }
    private var backdrop: Color { Color(white: sg_canvas_white(state, shade)) }

    @ViewBuilder private var backgroundMenu: some View {
        if !state.full && state.lights == 0 {
            Text("Background Colour")
            ForEach(Self.shades.indices, id: \.self) { index in
                Toggle(Self.shades[index], isOn: Binding(
                    get: { Int(shade) == index },
                    set: { _ in canvasShade = index }
                ))
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = WorkspaceLayout(size: geometry.size, leftVisible: state.sidebar && !state.full,
                                         rightVisible: state.inspector && !state.full && lib.active != nil)
            workspace(layout)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background(.black)
        .background(WorkspaceKeys(presenting: lib.presenting, handle: handle))
        .onAppear { lib.undo = undo }
        .onDisappear { secondary.panel?.close() }
        .onChange(of: undo) { lib.undo = undo }
        .studioOverlay(presented: lib.sheet != nil, cancel: lib.cancelPresentation) {
            if let sheet = lib.sheet {
                Group {
                    switch sheet {
                    case .copySettings, .syncSettings:
                        SettingsPicker(lib: lib, syncing: sheet == .syncSettings, groups: lib.copyGroups)
                    case .ingest: ImportWorkspace(lib: lib).padding(12)
                    case .findOriginals: FindOriginals(lib: lib)
                    case .statistics: StatisticsSheet(photos: lib.visible, scope: lib.scope.title, dismiss: lib.cancelPresentation)
                    default: Dialog(lib: lib, sheet: sheet)
                    }
                }.id(sheet)
            }
        }
        .studioOverlay(presented: lib.error != nil, cancel: lib.cancelPresentation) {
            if let error = lib.error {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Silvergrain", systemImage: "exclamationmark.triangle").font(.headline)
                    StudioForm { Text(error).textSelection(.enabled) }
                    Button("OK", action: lib.cancelPresentation).keyboardShortcut(.defaultAction)
                        .buttonStyle(StudioButtonStyle(primary: true)).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(20).frame(width: 420).background(Color.panel).border(.black)
            }
        }
        .onChange(of: lib.presenting) { browsing = !lib.presenting }
    }

    private func workspace(_ layout: WorkspaceLayout) -> some View {
        VStack(spacing: 0) {
            if state.header && !state.full { moduleBar(height: layout.header) }
            HStack(spacing: layout.gap) {
                if layout.left > 0 { leftPanel(layout) }
                VStack(spacing: 0) {
                    ZStack { stage }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle()).focusable().focusEffectDisabled().focused($browsing)
                        .simultaneousGesture(TapGesture().onEnded { browsing = true })
                        .onAppear { browsing = true }
                        .onChange(of: lib.develop) { browsing = true }
                        .onChange(of: lib.scope) { browsing = true }
                    if !state.full && state.toolbar { toolbar(layout) }
                }.frame(width: layout.canvas).background(backdrop).clipped()
                if state.inspector, !state.full, let photo = lib.active {
                    Inspector(lib: lib, photo: photo)
                        .environment(\.activeAdjustment, adjustment?.name)
                        .environment(\.targetAdjustment, { name, value, range, digits in
                            selectedAdjustment = AdjustmentTarget(name: name, value: value, scale: SliderScale(range, digits: digits))
                        })
                        .frame(width: layout.right).background(Color.panel).clipped()
                }
            }
            if !state.full {
                status.padding(.horizontal, layout.stripInset).frame(height: layout.statusHeight)
                if state.strip, lib.current != nil { filmstrip(layout) }
            }
        }
    }

    func moduleBar(height: CGFloat) -> some View {
        HStack(spacing: 0) {
            Image(systemName: "camera.aperture").font(.system(size: 23)).foregroundStyle(Color(white: 0.78))
            Text("Silvergrain").font(.system(size: 16, weight: .medium)).padding(.leading, 8)
            Divider().frame(height: 15).padding(.horizontal, 12)
            Menu {
                ProjectActions(projects: projects)
            } label: {
                Text(projects.title).lineLimit(1).truncationMode(.middle)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 235, alignment: .leading)
            .menuStyle(.borderlessButton).disabled(projects.busy)
            .help(projects.current?.path ?? "Project files and catalogue export")
            Spacer()
            module("Library", develop: false, height: height).help("Grid (G)")
            Divider().frame(height: 15)
            module("Develop", develop: true, height: height).help("Develop (D)")
        }.padding(.horizontal, 16).frame(height: height).background(Color(white: 0.036))
    }

    func leftPanel(_ layout: WorkspaceLayout) -> some View {
        VStack(spacing: 0) {
            if let photo = lib.active {
                HStack {
                    Image(systemName: "arrowtriangle.down.fill").font(.caption)
                    Text("Navigator").font(.system(size: 14))
                    Spacer()
                    Button("FIT") { lib.send(.magnify(-1)) }.foregroundStyle(!state.zoom ? .primary : .secondary)
                    Button("2×") { lib.send(.magnify(1)) }.foregroundStyle(state.zoom ? .primary : .secondary)
                }.font(.caption).buttonStyle(.plain).padding(.horizontal, 10).frame(height: 29)
                FrameView(engine: lib.viewer, photo: lib.cropPreview(photo), edge: 512,
                          originalRevision: lib.originalRevision, before: lib.before)
                    .padding(8).frame(maxWidth: .infinity).frame(height: layout.navigator)
                    .background(Color(white: 0.15)).border(.black.opacity(0.7)).padding(.horizontal, 6)
                    .onTapGesture { lib.send(.space) }
            }
            Sidebar(lib: lib)
            Divider()
            HStack(spacing: 5) {
                if lib.develop {
                    Button { lib.beginSettings(.copySettings) } label: { Text("Copy…").frame(maxWidth: .infinity) }
                        .help("Choose settings to copy (⇧⌘C)")
                    Button { lib.paste() } label: { Text("Paste").frame(maxWidth: .infinity) }
                        .disabled(lib.copied == nil).help("Paste copied settings (⇧⌘V)")
                } else {
                    Button { lib.sheet = .ingest } label: { Text("Import…").frame(maxWidth: .infinity) }
                        .disabled(lib.job != nil).help("Import (⇧⌘I)")
                    Button { lib.sheet = .export } label: { Text("Export…").frame(maxWidth: .infinity) }
                        .disabled(lib.current == nil || lib.job != nil).help("Export (⇧⌘E)")
                }
            }.buttonStyle(ClassicActionStyle()).padding(.leading, layout.stripInset).padding(.trailing, 6).padding(.vertical, 5)
        }.frame(width: layout.left).background(Color.panel).clipped()
    }

    func toolbar(_ layout: WorkspaceLayout) -> some View {
        HStack(spacing: layout.toolbarSpacing) {
            if !single {
                Button { lib.send(.grid) } label: {
                    ClassicToolIcon(symbol: "square.grid.2x2.fill", active: true)
                }.help("Grid (G)").accessibilityLabel("Grid")
            }
            Button {
                if lib.compare { lib.send(.compare) }
                else if !lib.develop { lib.send(.loupe) }
                else if lib.before { lib.send(.before) }
                else if state.zoom { lib.send(.zoom) }
            } label: { ClassicToolIcon(symbol: "rectangle", active: single && !lib.compare) }.help("Loupe")
            if single {
                Button { lib.send(.compare) } label: { ClassicToolIcon(symbol: "rectangle.split.2x1", active: lib.compare) }.help("Before and after (Y)")
                Button(lib.before ? "Show edits" : "Original") { lib.send(.before) }
                Spacer()
                if lib.sampling && !layout.compactToolbar { Text("Click a neutral area").font(.caption) }
                Button(state.zoom ? "Fit" : "2×") { lib.send(.zoom) }
            } else {
                if !layout.compactToolbar { Text("Sort").foregroundStyle(.secondary) }
                StudioPicker("Sort", selection: $lib.ordering, options: Ordering.allCases) { $0.rawValue }
                    .frame(width: 122)
                Spacer()
                DevelopRail("Thumbnail size", value: $lib.thumbnail, range: WorkspaceLayout.Grid.thumbnailRange,
                            neutral: WorkspaceLayout.Grid.defaultThumbnail)
                    .frame(width: layout.thumbnailRail).help("Thumbnail size")
            }
            Button { lib.send(.sidebar) } label: { Image(systemName: "sidebar.left") }.help("Left panel (F7)")
            Button { lib.send(.inspector) } label: { Image(systemName: "sidebar.right") }.help("Right panel (F8)")
        }
        .buttonStyle(.plain).controlSize(.small).padding(.horizontal, layout.compactToolbar ? 6 : 10)
        .frame(height: layout.toolbarHeight)
        .background(LinearGradient(colors: [Color(white: 0.32), Color(white: 0.23)], startPoint: .top, endPoint: .bottom))
        .overlay(Rectangle().strokeBorder(.black.opacity(0.5)).allowsHitTesting(false))
    }

    private var scopeTitle: String {
        if case .album(let name) = lib.scope { return "Collection · " + name }
        if case .folder = lib.scope { return "Folder · " + lib.scope.title }
        return lib.scope.title
    }

    private func displayButton(_ number: Int, active: Bool, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(String(number)).font(.system(size: 12, weight: .heavy))
                .frame(width: 26, height: 16)
                .overlay(Rectangle().strokeBorder(lineWidth: 1))
                .overlay(alignment: .top) { Rectangle().frame(height: 2.5) }
                .foregroundStyle(Color(white: active ? 0.68 : 0.38))
                .frame(height: 24).contentShape(Rectangle())
        }.help(title).accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : [])
    }

    var status: some View {
        HStack(spacing: 6) {
            displayButton(1, active: true, title: "Full view in main window (F)") { lib.send(.full) }
                .disabled(lib.current == nil)
            displayButton(2, active: secondary.panel != nil, title: "Toggle secondary preview") { secondary.toggle(lib) }
                .disabled(lib.current == nil && secondary.panel == nil)
            Divider().frame(height: 16).padding(.horizontal, 3)
            HStack(spacing: 0) {
                Button { lib.send(.grid) } label: {
                    ClassicToolIcon(symbol: "square.grid.2x2.fill", active: !single)
                }.help("Grid (G)").accessibilityLabel("Grid")
                Button { lib.step(-1) } label: { ClassicToolIcon(symbol: "arrow.left", active: false) }
                Button { lib.step(1) } label: { ClassicToolIcon(symbol: "arrow.right", active: false) }
            }
            Divider().frame(height: 16)
            Text(scopeTitle).lineLimit(1).truncationMode(.middle).padding(.trailing, 9)
                .help(lib.selectedFolder ?? scopeTitle)
            Text("\(photoCountLabel(lib.visible.count)) / \(lib.selected.count) selected").monospacedDigit().layoutPriority(1)
            if let photo = lib.active {
                Text(photo.name).lineLimit(1).truncationMode(.middle).foregroundStyle(Color(white: 0.83))
                    .help(photo.name)
                if photo.virtualCopy != nil {
                    Text("Virtual copy").font(.system(size: 11)).layoutPriority(1)
                        .help("Independent edits of the same original file")
                }
                if let issue = lib.issue(for: photo) {
                    Button { lib.sheet = .findOriginals } label: {
                        Label(issue.badgeTitle, systemImage: issue.badgeSymbol)
                            .foregroundStyle(.orange).frame(height: 24).contentShape(Rectangle())
                    }
                    .fixedSize().layoutPriority(1)
                    .disabled(projects.busy || lib.selected.isEmpty)
                    .accessibilityLabel("\(issue.badgeTitle) original. Find Originals for selection")
                    .help(issue.badgeHelp + "\nFind Originals for selected photos…")
                }
            }
            Spacer(minLength: 2)
            if let job = lib.job {
                ProgressView().controlSize(.small)
                Button("Stop") { job.cancel() }.controlSize(.small)
            } else if lib.checkingOriginals {
                Button { lib.monitor?.cancel() } label: {
                    Label("Checking originals…", systemImage: "stop.circle")
                }.help("Stop checking originals").accessibilityLabel("Stop checking originals")
            }
            if lib.status != "Ready", !lib.checkingOriginals || lib.job != nil { Text(lib.status).lineLimit(1).help(lib.status) }
            if lib.develop, let adjustment {
                Text("±  " + adjustment.name.replacingOccurrences(of: "/", with: " › "))
                    .lineLimit(1).truncationMode(.middle)
            }
            if lib.develop, lib.autoSync {
                Button("Auto Sync") { lib.autoSync = false }
                    .fixedSize().foregroundStyle(Color.selectionInk).help("Turn off Auto Sync")
            }
            Button { lib.send(.strip) } label: {
                Image(systemName: state.strip ? "arrowtriangle.down.fill" : "arrowtriangle.up.fill")
                    .font(.system(size: 9)).frame(width: 22, height: 24).contentShape(Rectangle())
            }.help("Filmstrip (F6)").accessibilityLabel("Toggle filmstrip")
        }
        .buttonStyle(.plain).lineLimit(1).font(.system(size: 12))
        .foregroundStyle(Color(white: 0.61)).background(.black)
    }

    func filmstrip(_ layout: WorkspaceLayout) -> some View {
        let items = lib.visible
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: layout.stripGap) {
                    ForEach(items.indices, id: \.self) { index in
                        let photo = items[index]
                        interactiveTile(photo) {
                            FilmstripCell(engine: lib.viewer, photo: photo, issue: lib.issue(for: photo), number: index + 1,
                                          current: lib.current == photo.id, selected: lib.selected.contains(photo.id),
                                          side: layout.stripCell.width, originalRevision: lib.originalRevision)
                        }
                    }
                }
            }
            .frame(height: layout.stripCell.height)
            .background(Color(white: 0.065))
            .padding(.horizontal, layout.stripInset)
            .padding(.top, layout.stripGap)
            .padding(.bottom, layout.stripInset)
            .background(.black)
            .onChange(of: lib.current, initial: true) { _, id in
                if let id, let index = items.firstIndex(where: { $0.id == id }) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    @ViewBuilder var stage: some View {
        if lib.photos.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "rectangle.stack").font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
                Text("Empty catalogue").font(.system(size: 17, weight: .medium))
                Text("Reference a folder or copy from a card.").foregroundStyle(.secondary)
                Button("Import photos…") { lib.sheet = .ingest }.buttonStyle(StudioButtonStyle()).disabled(lib.job != nil)
            }
        } else if let photo = lib.active {
            if single || state.full {
                GeometryReader { area in
                    let layout = WorkspaceLayout.Comparison(size: area.size, width: photo.width,
                                                             height: photo.height, turns: photo.edits.turns)
                    let split = layout.stacked ? AnyLayout(VStackLayout(spacing: layout.gap))
                                               : AnyLayout(HStackLayout(spacing: layout.gap))
                    split {
                        if lib.compare {
                            FrameView(engine: lib.viewer, photo: photo, edge: 2048, originalRevision: lib.originalRevision, before: true)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).overlay(alignment: .topLeading) { Text("Before").padding(4).background(.black.opacity(0.6)) }
                        }
                        let frame = FrameView(engine: lib.viewer, photo: lib.cropPreview(photo, showFullFrame: true), edge: 2048,
                                              originalRevision: lib.originalRevision, before: lib.before && !lib.compare,
                                              clipping: lib.clipping,
                                              cropEditor: lib.cropTool ? lib : nil,
                                              sampling: lib.sampling ? { point in lib.autoAdjust(photo, whiteBalance: true, point: point) } : nil)
                        Group {
                            if state.zoom {
                                GeometryReader { geo in
                                    let enlarged = WorkspaceLayout.zoomed(geo.size)
                                    ScrollView([.horizontal, .vertical]) {
                                        frame.frame(width: enlarged.width, height: enlarged.height)
                                    }.defaultScrollAnchor(.center)
                                }
                            } else {
                                frame.frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .onTapGesture(count: 2) { lib.send(.zoom) }
                    }
                    .frame(width: area.size.width, height: area.size.height)
                    .overlay(alignment: .topLeading) {
                        if state.info != 0 && !lib.compare {
                            VStack(alignment: .leading) {
                                Text(photo.name).font(.headline)
                                Text(state.info == 1 ? photo.displayCapture : photo.camera + "  " + photo.lens)
                                Text(state.info == 1 ? "\(photo.width) × \(photo.height)" : photo.settings)
                            }
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.white).shadow(color: .black, radius: 2)
                            .padding(10).allowsHitTesting(false)
                        }
                    }
                }
                .padding(state.full ? 0 : 14)
                .contentShape(Rectangle())
                .contextMenu { backgroundMenu }
            } else {
                GeometryReader { viewport in
                    let grid = WorkspaceLayout.Grid(width: viewport.size.width, preferred: lib.thumbnail,
                                                    height: viewport.size.height, style: state.grid_style)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: grid.gap), count: grid.columns), spacing: grid.gap) {
                                ForEach(lib.visible) { item in
                                    interactiveTile(item) { tile(item, height: grid.height) }.id(item.id)
                                }
                            }.padding(grid.inset)
                        }
                        .onChange(of: lib.current, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
                    }
                }
            }
        } else if let folder = lib.selectedFolder {
            VStack(spacing: 12) {
                Label("No matching photos in " + FolderRow.label(folder), systemImage: "folder")
                    .font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                HStack {
                    if !lib.includeSubfolders && lib.hasNestedPhotos {
                        Button("Include subfolders") { lib.includeSubfolders = true }
                    }
                    if lib.filter != SavedFilter(name: "") {
                        Button("Clear filters") { lib.clearFilters() }
                    }
                    Button("All photos") { lib.scope = .all }
                }.buttonStyle(StudioButtonStyle())
            }.padding(12)
        } else {
            ContentUnavailableView {
                if lib.scope == .unavailable && lib.unavailableCount == 0 {
                    Label(lib.checkingOriginals ? "Checking originals…" : "No unavailable photos", systemImage: "checkmark.circle")
                } else {
                    Label("No matching photos", systemImage: "line.3.horizontal.decrease.circle")
                }
            } actions: {
                Button("Show all") { lib.clearFilters(); lib.scope = .all }
            }
        }
    }

    private func gridBadges(_ item: Photo) -> some View {
        HStack(spacing: 3) {
            if item.flag != .none {
                Image(systemName: item.flag == .pick ? "flag.fill" : "xmark.circle.fill")
                    .font(.caption).padding(4).background(.black.opacity(0.7))
            }
            Spacer(minLength: 0)
            if let issue = lib.issue(for: item) {
                ViewThatFits(in: .horizontal) {
                    Label(issue.badgeTitle, systemImage: issue.badgeSymbol).fixedSize()
                    Image(systemName: issue.badgeSymbol)
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                .padding(4).background(.black.opacity(0.86))
                .accessibilityLabel("\(item.name), \(issue.badgeTitle) original")
                .help(issue.badgeTitle + " · " + issue.badgeHelp)
            }
            if item.edits.framing != nil {
                Image(systemName: "crop").font(.caption).padding(4).background(.black.opacity(0.7))
                    .accessibilityLabel("Imported crop").help("Imported crop · Press R to replace or reset")
            }
        }.padding(3)
    }

    func tile(_ item: Photo, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            FrameView(engine: lib.viewer, photo: item, edge: 640, originalRevision: lib.originalRevision)
                .labelStyle(.iconOnly)
                .frame(maxWidth: .infinity).frame(height: height)
                .overlay(alignment: .top) { gridBadges(item) }
                .overlay(alignment: .bottomLeading) {
                    if item.virtualCopy != nil {
                        Text("Virtual copy").font(.system(size: 10, weight: .medium)).lineLimit(1)
                            .foregroundStyle(.white).padding(.horizontal, 4).padding(.vertical, 2)
                            .background(.black.opacity(0.75)).padding(4)
                            .help("Virtual copy of \(item.name)")
                    }
                }
            if state.grid_style != 0 {
                HStack(spacing: 4) {
                    Text(item.name).truncationMode(.middle).lineLimit(1).help(item.name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(repeating: "★", count: item.rating)).foregroundStyle(Color.selectionInk)
                        .fixedSize(horizontal: true, vertical: false)
                }.font(.caption).padding(.horizontal, 7).frame(height: 23)
                if state.grid_style == 2 {
                    Text(item.settings.isEmpty ? item.camera : item.settings)
                        .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 7)
                        .frame(height: 19, alignment: .top)
                }
            }
        }
        .background(Color(white: lib.selected.contains(item.id) ? 0.32 : 0.18))
        .clipped()
        .overlay(Rectangle().strokeBorder(lib.selected.contains(item.id) ? Color.selectionInk : .clear, lineWidth: lib.current == item.id ? 2 : 1))
    }

    private func interactiveTile(_ item: Photo, @ViewBuilder content: () -> some View) -> some View {
        content().contentShape(Rectangle())
        .onTapGesture(count: 2) { lib.select(item); if !lib.develop { lib.send(.loupe) } }
        .onTapGesture { lib.select(item, modifiers: NSEvent.modifierFlags) }
        .draggable(CollectionItem(id: item.id, url: item.url))
        .contextMenu {
            Button("Adjust capture time…") { if !lib.selected.contains(item.id) { lib.select(item) }; lib.sheet = .time }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("Locate Original…") { lib.locateOriginal(item) }.disabled(projects.busy)
            if case .album(let name) = lib.scope {
                Button("Remove from collection") { lib.change([item.id]) { $0.albums.remove(name) } }
            }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if lib.presenting, event.keyCode == 53 {
            if !event.isARepeat { lib.cancelPresentation() }
            return true
        }
        guard !lib.presenting, let input = WorkspaceShortcut.input(event),
              let key = WorkspaceShortcut.resolve(input, modifiers: event.modifierFlags,
                                                  develop: lib.develop, single: single, cropping: lib.cropTool)
        else { return false }
        if event.isARepeat && !key.allowsRepeat { return true }
        if key == .ingest {
            if lib.job == nil { lib.sheet = .ingest }
            return true
        }
        guard let photo = lib.active else { return false }
        if lib.send(key) { return true }
        switch key {
        case .export: if lib.job == nil { lib.sheet = .export }
        case .adjust(let direction, let coarse, let fine):
            guard let adjustment else { return false }
            adjustment.step(direction, coarse: coarse, fine: fine, in: lib)
        case .mono: lib.monochrome()
        case .copy: lib.beginSettings(.copySettings)
        case .syncSettings: lib.beginSettings(.syncSettings)
        case .syncImmediate: lib.syncImmediately()
        case .matchTotalExposures: if !projects.busy { lib.matchTotalExposures() }
        case .pastePrevious: lib.applyPrevious()
        case .autoSync: if lib.selected.count > 1 { lib.autoSync = true }
        case .paste: lib.paste()
        case .reset: lib.commit(photo, Edits(), reset: true)
        case .auto(let balance): if lib.job == nil { lib.autoAdjust(photo, whiteBalance: balance) }
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([photo.url])
        case .selectAll: lib.selected = Set(lib.visible.map(\.id))
        case .rotate(let turn): lib.mark { $0.edits.turns = Int(sg_rotate(Int32(truncatingIfNeeded: $0.edits.turns), Int32(turn))) }
        case .navigate(let delta, let extend): lib.step(delta, extend: extend)
        case .rate(let stars, let advance): mark(advance) { $0.rating = stars }
        case .flag(let flag, let advance): mark(advance) { $0.flag = flag }
        case .star(let delta): lib.mark { $0.rating = Int(sg_next_rating(Int32(clamping: $0.rating), Int32(delta))) }
        // Consumed above by Zig or the import handler. Enumerate them so
        // adding a command always requires an explicit routing decision.
        case .swapCropAspect, .acceptCrop, .grid, .loupe, .develop, .gridStyle, .info, .full, .lights, .clipping, .crop, .balance,
             .compare, .zoom, .before, .space, .panels, .escape, .header, .strip, .sidebar, .inspector,
             .toolbar, .resize, .magnify, .ingest: return false
        }
        return true
    }

    private func mark(_ advance: Bool, _ change: (inout Photo) -> Void) {
        // Remember the neighbour before a rating filter or sort changes the list.
        let next = advance ? lib.neighbor(1)?.id : nil
        lib.mark(change)
        if let next, lib.error == nil, let item = lib.visible.first(where: { $0.id == next }) {
            lib.select(item)
        }
    }
}

// Use SwiftUI's property wrapper on Command Line Tools installs without the State macro plugin.
typealias ViewState<Value> = State<Value>
