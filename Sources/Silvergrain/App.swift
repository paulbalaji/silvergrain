import SwiftUI
import Grain

extension Color {
    static let selectionInk = Color(white: 0.93)
    static let panel = Color(white: 0.17)
    static let stage = Color(white: 0.074)
}

@main struct Silvergrain: App {
    @ViewState private var projects = Projects()
    private var library: Library? { projects.library }

    var body: some Scene {
        Window("Silvergrain", id: "main") {
            Group {
                if let library { Workspace(lib: library, projects: projects).id(ObjectIdentifier(library)) }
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
        .defaultSize(width: 1320, height: 830)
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

struct Workspace: View {
    @Bindable var lib: Library
    let projects: Projects
    @ViewState private var size = 210.0
    @ViewState private var inspector = true
    @ViewState private var sidebar = true
    @Environment(\.undoManager) private var undo
    @FocusState private var browsing: Bool
    @ViewState private var zoom = false
    @ViewState private var strip = true
    @ViewState private var showToolbar = true
    @ViewState private var adjustment: AdjustmentTarget?

    func module(_ title: String, develop: Bool, height: CGFloat) -> some View {
        let active = lib.develop == develop
        return Button { lib.develop = develop; browsing = true } label: {
            Text(title).font(.system(size: 17, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .secondary)
                .padding(.horizontal, 13).frame(height: height)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(develop && lib.current == nil)
    }

    @ViewState private var header = true
    @ViewState private var lights = 0
    @ViewState private var full = false
    @ViewState private var gridStyle = 1
    @ViewState private var info = 0

    private var single: Bool { lib.develop || lib.loupe }
    private var backdrop: Color {
        if lights > 0 || full { return Color(white: lights == 1 ? 0.09 : 0) }
        return single ? Color(white: 0.54) : Color.stage
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = WorkspaceLayout(size: geometry.size, leftVisible: sidebar && !full,
                                         rightVisible: inspector && !full && lib.active != nil)
            workspace(layout)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background(.black)
        .background(WorkspaceKeys(handle: handle))
        .modifier(CardMonitor(lib: lib))
        .onAppear { lib.loadPresets(); lib.undo = undo }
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
            if header && !full { moduleBar(height: layout.header) }
            HStack(spacing: 1) {
                if layout.left > 0 { leftPanel(layout) }
                VStack(spacing: 0) {
                    ZStack { stage(width: layout.canvas) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle()).focusable().focusEffectDisabled().focused($browsing)
                        .simultaneousGesture(TapGesture().onEnded { browsing = true })
                        .onAppear { browsing = true }
                        .onChange(of: lib.develop) {
                            if !lib.develop { lib.sampling = false; lib.cropTool = false }
                            lib.before = false
                            browsing = true
                        }
                        .onChange(of: lib.scope) { browsing = true }
                    if !full && showToolbar { toolbar(compact: layout.canvas < 510) }
                }.frame(width: layout.canvas).background(backdrop).clipped()
                if inspector, !full, let photo = lib.active {
                    Inspector(lib: lib, photo: photo)
                        .environment(\.activeAdjustment, adjustment?.name)
                        .environment(\.targetAdjustment, { name, value, range, digits in
                            adjustment = AdjustmentTarget(name: name, value: value, scale: SliderScale(range, digits: digits))
                        })
                        .frame(width: layout.right).background(Color.panel).clipped()
                }
            }
            if !full {
                status
                if strip, lib.current != nil { filmstrip(height: layout.strip) }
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
                    Button("FIT") { zoom = false }.foregroundStyle(!zoom ? .primary : .secondary)
                    Button("2×") { zoom = true; if !single { lib.loupe = true } }.foregroundStyle(zoom ? .primary : .secondary)
                }.font(.caption).buttonStyle(.plain).padding(.horizontal, 10).frame(height: 29)
                FrameView(engine: lib.viewer, photo: lib.previewPhoto(photo), edge: 512, before: lib.before)
                    .padding(8).frame(maxWidth: .infinity).frame(height: layout.navigator)
                    .background(Color(white: 0.15)).border(.black.opacity(0.7)).padding(.horizontal, 6)
                    .onTapGesture { if !single { lib.loupe = true } else { zoom.toggle() } }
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

    func toolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 11) {
            Button { sidebar.toggle() } label: { Image(systemName: "sidebar.left") }
            Button { lib.develop = false; lib.loupe = false } label: { Image(systemName: "square.grid.2x2") }.help("Grid (G)")
            Button { lib.develop = false; lib.loupe = true } label: { Image(systemName: "rectangle") }.help("Loupe (E)")
            if single {
                Button { lib.compare.toggle() } label: { Image(systemName: "rectangle.split.2x1") }.help("Before and after (Y)")
                    .foregroundStyle(lib.compare ? Color.selectionInk : .primary)
                Button(lib.before ? "Show edits" : "Original") { lib.before.toggle() }
                Spacer()
                if lib.sampling && !compact { Text("Click a neutral area").font(.caption) }
                Button(zoom ? "Fit" : "2×") { zoom.toggle() }
            } else {
                if !compact { Text("Sort").foregroundStyle(.secondary) }
                StudioPicker("Sort", selection: $lib.ordering, options: Ordering.allCases) { $0.rawValue }
                    .frame(width: 122)
                Spacer()
                DevelopRail("Thumbnail size", value: $size, range: 130...330, neutral: 210)
                    .frame(width: compact ? 64 : 88).help("Thumbnail size")
            }
            Button { inspector.toggle() } label: { Image(systemName: "sidebar.right") }
        }.buttonStyle(.plain).controlSize(.small).padding(.horizontal, 12).frame(height: 32).background(Color(white: 0.23))
    }

    var status: some View {
        HStack {
            Button { strip.toggle() } label: { Image(systemName: strip ? "chevron.down" : "chevron.up") }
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
        }.lineLimit(1).font(.system(size: 11)).foregroundStyle(Color(white: 0.74)).padding(.horizontal, 13).frame(height: 28)
    }

    func filmstrip(height: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 1) {
                    ForEach(lib.visible) { p in tile(p, height: height - 14, small: true).frame(width: (height - 14) * 1.4).id(p.id) }
                }
            }.frame(height: height).padding(.horizontal, 7)
            .onChange(of: lib.current, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    @ViewBuilder func stage(width: CGFloat) -> some View {
        if lib.photos.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "rectangle.stack").font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
                Text("Empty catalogue").font(.system(size: 17, weight: .medium))
                Text("Reference a folder or copy from a card.").foregroundStyle(.secondary)
                Button("Import photos…") { lib.sheet = .ingest }.buttonStyle(StudioButtonStyle()).disabled(lib.job != nil)
            }
        } else if let photo = lib.active {
            if single || full {
                GeometryReader { area in
                    let rotated = photo.edits.turns % 2 != 0
                    let aspect = CGFloat(rotated ? photo.height : photo.width) / CGFloat(max(1, rotated ? photo.width : photo.height))
                    let stack = WorkspaceLayout.stackComparison(size: area.size, aspect: aspect)
                    let split = stack ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
                    split {
                        if lib.compare {
                            FrameView(engine: lib.viewer, photo: photo, edge: 2048, before: true)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).overlay(alignment: .topLeading) { Text("Before").padding(4).background(.black.opacity(0.6)) }
                        }
                        let frame = FrameView(engine: lib.viewer, photo: lib.previewPhoto(photo), edge: 2048,
                                              before: lib.before && !lib.compare, clipping: lib.clipping,
                                              sampling: lib.sampling ? { point in lib.autoAdjust(photo, whiteBalance: true, point: point) } : nil)
                        Group {
                            if zoom {
                                GeometryReader { geo in
                                    ScrollView([.horizontal, .vertical]) {
                                        frame.frame(width: geo.size.width * 2, height: geo.size.height * 2)
                                    }.defaultScrollAnchor(.center)
                                }
                            } else {
                                frame.frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .onTapGesture(count: 2) { zoom.toggle() }
                    }
                    .frame(width: area.size.width, height: area.size.height)
                    .overlay(alignment: .topLeading) {
                        if info != 0 && !lib.compare {
                            VStack(alignment: .leading) {
                                Text(photo.name).font(.headline)
                                Text(info == 1 ? photo.displayCapture : photo.camera + "  " + photo.lens)
                                Text(info == 1 ? "\(photo.width) × \(photo.height)" : photo.settings)
                            }
                            .lineLimit(1).truncationMode(.middle).shadow(color: .black, radius: 2)
                            .padding(10).allowsHitTesting(false)
                        }
                    }
                }.padding(full ? 0 : 14)
            } else {
                let grid = WorkspaceLayout.Grid(width: width, preferred: size)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: grid.columns), spacing: 3) {
                            ForEach(lib.visible) { item in tile(item, height: grid.cell * 0.72).id(item.id) }
                        }.padding(5)
                    }
                    .onChange(of: lib.current, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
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
            if !small && gridStyle != 0 {
                HStack {
                    Text(item.name).truncationMode(.middle).lineLimit(1)
                    Spacer()
                    Text(String(repeating: "★", count: item.rating)).foregroundStyle(Color.selectionInk)
                }.font(.caption).padding(.horizontal, 7).frame(height: 23)
                if gridStyle == 2 {
                    Text(item.settings.isEmpty ? item.camera : item.settings)
                        .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 7).padding(.bottom, 5)
                }
            }
        }.padding(small ? 5 : 0)
        .background(Color(white: small ? (lib.current == item.id ? 0.94 : lib.selected.contains(item.id) ? 0.78 : 0.48) : (lib.selected.contains(item.id) ? 0.32 : 0.18)))
        .clipped()
        .overlay(Rectangle().strokeBorder(lib.selected.contains(item.id) ? Color.selectionInk : .clear, lineWidth: lib.current == item.id ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { lib.select(item); if !lib.develop { lib.loupe = true } }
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
        switch key {
        case .ingest: break
        case .export: if lib.job == nil { lib.sheet = .export }
        case .adjust(let direction, let coarse, let fine):
            guard let adjustment else { return false }
            adjustment.step(direction, coarse: coarse, fine: fine, in: lib)
        case .resize(let direction): size = min(330, max(130, size + Double(direction) * 20))
        case .magnify(let direction): zoom = direction > 0
        case .copy: lib.copied = photo.edits
        case .paste: lib.paste()
        case .reset: lib.commit(photo, Edits(), reset: true)
        case .auto(let balance): if lib.job == nil { lib.autoAdjust(photo, whiteBalance: balance) }
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([photo.url])
        case .selectAll: lib.selected = Set(lib.visible.map(\.id))
        case .rotate(let turn): lib.mark { $0.edits.turns = ($0.edits.turns + turn + 4) % 4 }
        case .navigate(let delta, let extend):
            if extend {
                guard let index = lib.visible.firstIndex(where: { $0.id == photo.id }),
                      lib.visible.indices.contains(index + delta) else { break }
                let next = lib.visible[index + delta]
                lib.selected.insert(next.id)
                lib.current = next.id
                lib.before = false
            } else { lib.step(delta) }
        case .space: if single { zoom.toggle() } else { lib.loupe = true }
        case .panels(let all):
            sidebar = !(sidebar || inspector || (all && (strip || header)))
            inspector = sidebar
            if all { strip = sidebar; header = sidebar }
        case .escape:
            if !full && !zoom && !lib.develop && !lib.compare { lib.loupe = false }
            full = false
            lib.sampling = false
            lib.cropTool = false
            lib.compare = false
            zoom = false
        case .gridStyle: gridStyle = (gridStyle + 1) % 3
        case .info: info = (info + 1) % 3
        case .header: header.toggle()
        case .strip: strip.toggle()
        case .sidebar: sidebar.toggle()
        case .inspector: inspector.toggle()
        case .toolbar: showToolbar.toggle()
        case .rate(let stars, let advance): mark(advance) { $0.rating = stars }
        case .flag(let flag, let advance): mark(advance) { $0.flag = flag }
        case .star(let delta): lib.mark { $0.rating = min(5, max(0, $0.rating + delta)) }
        case .grid, .loupe:
            lib.develop = false
            lib.loupe = key == .loupe
            lib.compare = false
            full = false
        case .develop: lib.develop = true; full = false
        case .full: full.toggle()
        case .lights(let direction): lights = (lights + direction + 3) % 3
        case .clipping: lib.clipping.toggle()
        case .crop: lib.develop = true; inspector = true; lib.cropTool.toggle(); lib.sampling = false
        case .balance: lib.develop = true; lib.sampling.toggle(); lib.cropTool = false
        case .mono: lib.monochrome()
        case .compare: lib.develop = true; lib.compare.toggle()
        case .zoom:
            if single { zoom.toggle() } else { lib.loupe = true; zoom = true }
        case .before: lib.before.toggle(); lib.compare = false
        }
        return true
    }

    private func mark(_ advance: Bool, _ change: (inout Photo) -> Void) {
        // Remember the neighbour before a rating filter or sort changes the list.
        let next = lib.visible.firstIndex { $0.id == lib.current }.flatMap { index in
            advance && lib.visible.indices.contains(index + 1) ? lib.visible[index + 1].id : nil
        }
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
