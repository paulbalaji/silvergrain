import SwiftUI
import Grain
import GrainZig

extension Color {
    static let selectionInk = Color(white: 0.93)
    static let panel = Color(white: 0.17)
    static let stage = Color(white: 0.074)
}

@_cdecl("sg_macos_run")
@MainActor public func runMacHost() { Silvergrain.main() }

struct Silvergrain: App {
    @ViewState private var projects = Projects()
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
                    Workspace(lib: library, projects: projects)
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
                    .disabled(library?.job != nil)
                Button("Export…") { library?.sheet = .export }.keyboardShortcut("e")
                    .disabled(library?.job != nil || library?.current == nil)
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
    return Workspace(lib: library, projects: Projects(library: library)).tint(.gray)
}

struct Workspace: View {
    @Bindable var lib: Library
    let projects: Projects
    @Environment(\.undoManager) private var undo
    @FocusState private var browsing: Bool
    private var state: sg_workspace { lib.workspace }
    @ViewState private var adjustment: AdjustmentTarget?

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
    private var backdrop: Color {
        if state.lights > 0 || state.full { return Color(white: state.lights == 1 ? 0.09 : 0) }
        return single ? Color(white: 0.54) : Color.stage
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = WorkspaceLayout(size: geometry.size, leftVisible: state.sidebar && !state.full,
                                         rightVisible: state.inspector && !state.full && lib.active != nil)
            workspace(layout)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background(.black)
        .background(WorkspaceKeys(handle: handle))
        .onAppear { lib.undo = undo }
        .onChange(of: undo) { lib.undo = undo }
        .sheet(item: $lib.sheet, onDismiss: { browsing = true }) { sheet in
            Dialog(lib: lib, sheet: sheet)
        }
        .alert("Silvergrain", isPresented: Binding(get: { lib.error != nil }, set: { if !$0 { lib.error = nil } })) {
            Button("OK") { lib.error = nil }
        } message: { Text(lib.error ?? "") }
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
                            adjustment = AdjustmentTarget(name: name, value: value, scale: SliderScale(range, digits: digits))
                        })
                        .frame(width: layout.right).background(Color.panel).clipped()
                }
            }
            if !state.full {
                status.frame(height: layout.statusHeight)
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
                FrameView(engine: lib.viewer, photo: lib.previewPhoto(photo), edge: 512, before: lib.before)
                    .padding(8).frame(maxWidth: .infinity).frame(height: layout.navigator)
                    .background(Color(white: 0.15)).border(.black.opacity(0.7)).padding(.horizontal, 6)
                    .onTapGesture { lib.send(.space) }
            }
            Sidebar(lib: lib)
            Divider()
            HStack(spacing: 5) {
                if lib.develop {
                    Button { lib.copied = lib.active?.edits } label: { Text("Copy").frame(maxWidth: .infinity) }
                        .help("Copy all edits (⇧⌘C)")
                    Button { lib.paste() } label: { Text("Paste").frame(maxWidth: .infinity) }
                        .disabled(lib.copied == nil).help("Paste all edits (⇧⌘V)")
                } else {
                    Button { lib.sheet = .ingest } label: { Text("Import…").frame(maxWidth: .infinity) }
                        .disabled(lib.job != nil).help("Import (⇧⌘I)")
                    Button { lib.sheet = .export } label: { Text("Export…").frame(maxWidth: .infinity) }
                        .disabled(lib.current == nil || lib.job != nil).help("Export (⇧⌘E)")
                }
            }.buttonStyle(StudioButtonStyle()).padding(6)
        }.frame(width: layout.left).background(Color.panel).clipped()
    }

    func toolbar(_ layout: WorkspaceLayout) -> some View {
        HStack(spacing: layout.toolbarSpacing) {
            Button { lib.send(.sidebar) } label: { Image(systemName: "sidebar.left") }
            Button { lib.send(.grid) } label: { Image(systemName: "square.grid.2x2") }.help("Grid (G)")
            Button { lib.send(.loupe) } label: { Image(systemName: "rectangle") }.help("Loupe (E)")
            if single {
                Button { lib.send(.compare) } label: { Image(systemName: "rectangle.split.2x1") }.help("Before and after (Y)")
                    .foregroundStyle(lib.compare ? Color.selectionInk : .primary)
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
            Button { lib.send(.inspector) } label: { Image(systemName: "sidebar.right") }
        }.buttonStyle(.plain).controlSize(.small).padding(.horizontal, 12).frame(height: layout.toolbarHeight).background(Color(white: 0.23))
    }

    var status: some View {
        HStack {
            Button { lib.send(.strip) } label: { Image(systemName: state.strip ? "chevron.down" : "chevron.up") }
                .buttonStyle(.plain).help("Filmstrip (F6)")
            Button { lib.step(-1) } label: { Image(systemName: "arrow.left") }.buttonStyle(.plain)
            Button { lib.step(1) } label: { Image(systemName: "arrow.right") }.buttonStyle(.plain)
            Text(lib.scope.title).lineLimit(1)
            Divider().frame(height: 12)
            Text("\(lib.visible.count) photos   /   \(lib.selected.count) selected").monospacedDigit()
            Text(lib.active?.name ?? "").lineLimit(1).truncationMode(.middle).foregroundStyle(.white)
            Spacer()
            if let job = lib.job {
                ProgressView().controlSize(.small)
                Button("Stop") { job.cancel() }.controlSize(.small)
            }
            if lib.status != "Ready" { Text(lib.status).lineLimit(1) }
            if lib.develop, let adjustment {
                Text("±  " + adjustment.name.replacingOccurrences(of: "/", with: " › "))
                    .lineLimit(1).truncationMode(.middle)
            }
            if lib.develop, lib.selected.count > 1, lib.autoSync { Text("Auto Sync").foregroundStyle(Color.selectionInk) }
        }.lineLimit(1).font(.system(size: 11)).foregroundStyle(Color(white: 0.74)).padding(.horizontal, 13)
    }

    func filmstrip(_ layout: WorkspaceLayout) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: layout.stripGap) {
                    ForEach(lib.visible) { p in tile(p, height: layout.stripCell.height, small: true).frame(width: layout.stripCell.width).id(p.id) }
                }
            }.frame(height: layout.strip).padding(.horizontal, layout.stripInset)
            .onChange(of: lib.current, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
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
                            FrameView(engine: lib.viewer, photo: photo, edge: 2048, before: true)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).overlay(alignment: .topLeading) { Text("Before").padding(4).background(.black.opacity(0.6)) }
                        }
                        let frame = FrameView(engine: lib.viewer, photo: lib.previewPhoto(photo), edge: 2048,
                                              before: lib.before && !lib.compare, clipping: lib.clipping,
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
                            .lineLimit(1).truncationMode(.middle).shadow(color: .black, radius: 2)
                            .padding(10).allowsHitTesting(false)
                        }
                    }
                }.padding(state.full ? 0 : 14)
            } else {
                GeometryReader { viewport in
                    let grid = WorkspaceLayout.Grid(width: viewport.size.width, preferred: lib.thumbnail,
                                                    height: viewport.size.height, style: state.grid_style)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: grid.gap), count: grid.columns), spacing: grid.gap) {
                                ForEach(lib.visible) { item in tile(item, height: grid.height).id(item.id) }
                            }.padding(grid.inset)
                        }
                        .onChange(of: lib.current, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("No matching photos", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Show all") { lib.clearFilters(); lib.scope = .all }
            }
        }
    }

    func tile(_ item: Photo, height: CGFloat, small: Bool = false) -> some View {
        VStack(spacing: 0) {
            FrameView(engine: lib.viewer, photo: item, edge: 640)
                .frame(maxWidth: .infinity).frame(height: height)
                .overlay(alignment: .topLeading) {
                    if item.flag != .none {
                        Image(systemName: item.flag == .pick ? "flag.fill" : "xmark.circle.fill")
                            .font(.caption).padding(4).background(.black.opacity(0.7)).padding(3)
                    }
                }
            if !small && state.grid_style != 0 {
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
        }.padding(small ? 5 : 0)
        .background(Color(white: small ? (lib.current == item.id ? 0.94 : lib.selected.contains(item.id) ? 0.78 : 0.48) : (lib.selected.contains(item.id) ? 0.32 : 0.18)))
        .clipped()
        .overlay(Rectangle().strokeBorder(lib.selected.contains(item.id) ? Color.selectionInk : .clear, lineWidth: lib.current == item.id ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { lib.select(item); if !lib.develop { lib.send(.loupe) } }
        .onTapGesture { lib.select(item, modifiers: NSEvent.modifierFlags) }
        .draggable(item.url)
        .contextMenu {
            Button("Adjust capture time…") { if !lib.selected.contains(item.id) { lib.select(item) }; lib.sheet = .time }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            if case .album(let name) = lib.scope {
                Button("Remove from collection") { lib.change([item.id]) { $0.albums.remove(name) } }
            }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard lib.sheet == nil, lib.error == nil, let input = WorkspaceShortcut.input(event),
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
        case .copy: lib.copied = photo.edits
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
        case .grid, .loupe, .develop, .gridStyle, .info, .full, .lights, .clipping, .crop, .balance,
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

struct FrameView: View {
    let engine: Imaging
    let photo: Photo
    let edge: Int
    var before = false
    var clipping = false
    var sampling: ((CGPoint) -> Void)?
    @ViewState private var frame: CGImage?
    @ViewState private var failed = false
    @ViewState private var showing = ""

    var body: some View {
        Group {
            if failed { Label("Unavailable", systemImage: "exclamationmark.triangle") }
            else if let frame, showing == photo.id {
                Image(decorative: frame, scale: 1).resizable().scaledToFit()
                    .overlay { if clipping { ClippingOverlay(image: frame) } }
                    .overlay {
                        if let sampling {
                            GeometryReader { geo in
                                Color.clear.contentShape(Rectangle()).onTapGesture { pt in
                                    sampling(CGPoint(x: pt.x / geo.size.width, y: pt.y / geo.size.height))
                                }
                            }
                        }
                    }
            } else { ProgressView().controlSize(.small) }
        }.task(id: Request(path: photo.id, edits: photo.edits, before: before)) {
            failed = false
            do {
                if edge == 2048, showing == photo.id { try await Task.sleep(for: .milliseconds(24)) }
                let image = try await engine.preview(photo, edge: edge, original: before)
                try Task.checkCancellation()
                showing = photo.id
                frame = image
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private struct Request: Hashable {
        let path: String
        let edits: Edits
        let before: Bool
    }
}

// Use SwiftUI's property wrapper on Command Line Tools installs without the State macro plugin.
typealias ViewState<Value> = State<Value>
