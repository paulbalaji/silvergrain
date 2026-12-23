import SwiftUI
import Grain

extension Color {
    static let amber = Color(red: 1, green: 0.69, blue: 0.32)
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
            .frame(minWidth: 1000, minHeight: 640)
            .preferredColorScheme(.dark).tint(.amber)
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

    func module(_ title: String, develop: Bool) -> some View {
        let active = lib.develop == develop
        return Button { lib.develop = develop; browsing = true } label: {
            Text(title).font(.system(size: 17, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .secondary)
                .padding(.horizontal, 13).frame(height: 42)
                .overlay(alignment: .bottom) { if active { Rectangle().fill(Color.amber).frame(height: 2) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(develop && lib.current == nil)
    }

    @ViewState private var header = true
    @ViewState private var lights = 0
    @ViewState private var full = false

    private var single: Bool { lib.develop || lib.loupe }
    private var backdrop: Color {
        if lights > 0 || full { return Color(white: lights == 1 ? 0.09 : 0) }
        return single ? Color(white: 0.54) : Color.stage
    }

    var body: some View {
        VStack(spacing: 0) {
            if header && !full { moduleBar }
            HStack(spacing: 1) {
                if sidebar && !full { leftPanel }
                VStack(spacing: 0) {
                    ZStack { stage }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle()).focusable().focusEffectDisabled().focused($browsing)
                        .simultaneousGesture(TapGesture().onEnded { browsing = true })
                        .onKeyPress { handle($0) }
                        .onAppear { browsing = true }
                        .onChange(of: lib.develop) {
                            if !lib.develop { lib.sampling = false; lib.cropTool = false }
                            lib.before = false
                            browsing = true
                        }
                        .onChange(of: lib.scope) { browsing = true }
                    if !full { toolbar }
                }.background(backdrop)
                if inspector, !full, let photo = lib.active {
                    Inspector(lib: lib, photo: photo).frame(width: 296).background(Color.panel)
                }
            }
            if !full {
                status
                if strip, lib.current != nil { filmstrip }
            }
        }
        .background(.black)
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

    var moduleBar: some View {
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
            HStack(spacing: 17) {
                Button { lib.sheet = .ingest } label: { Label("Import", systemImage: "square.and.arrow.down") }
                    .disabled(lib.job != nil)
                Button { lib.sheet = .export } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .disabled(lib.current == nil || lib.job != nil)
            }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary).padding(.trailing, 22)
            module("Library", develop: false).help("Grid (G)")
            Divider().frame(height: 15)
            module("Develop", develop: true).help("Develop (D)")
        }.padding(.horizontal, 16).frame(height: 46).background(Color(white: 0.036))
    }

    var leftPanel: some View {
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
                    .padding(8).frame(maxWidth: .infinity).frame(height: 162)
                    .background(Color(white: 0.15)).border(.black.opacity(0.7)).padding(.horizontal, 6)
                    .onTapGesture { if !single { lib.loupe = true } else { zoom.toggle() } }
            }
            Sidebar(lib: lib)
            if lib.develop {
                Divider()
                HStack {
                    Button("Copy") { lib.copied = lib.active?.edits }.help("Copy all edits (⇧⌘C)")
                    Divider().frame(height: 14)
                    Button("Paste") { lib.paste() }.disabled(lib.copied == nil).help("Paste all edits (⇧⌘V)")
                }.buttonStyle(.plain).frame(height: 32)
            }
        }.frame(width: lib.develop ? 237 : 205).background(Color.panel)
    }

    var toolbar: some View {
        HStack(spacing: 11) {
            Button { sidebar.toggle() } label: { Image(systemName: "sidebar.left") }
            Button { lib.develop = false; lib.loupe = false } label: { Image(systemName: "square.grid.2x2") }.help("Grid (G)")
            Button { lib.develop = false; lib.loupe = true } label: { Image(systemName: "rectangle") }.help("Loupe (E)")
            if single {
                Button { lib.compare.toggle() } label: { Image(systemName: "rectangle.split.2x1") }.help("Before and after (Y)")
                    .foregroundStyle(lib.compare ? Color.amber : .primary)
                Button(lib.before ? "Show edits" : "Original") { lib.before.toggle() }
                Spacer()
                if lib.sampling { Text("Click a neutral area").font(.caption) }
                Button(zoom ? "Fit" : "2×") { zoom.toggle() }
            } else {
                Picker("Sort", selection: $lib.ordering) {
                    ForEach(Ordering.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().frame(width: 116)
                Spacer()
                Slider(value: $size, in: 130...330).frame(width: 70).help("Thumbnail size")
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
            if lib.develop, lib.selected.count > 1, lib.autoSync { Text("Auto Sync").foregroundStyle(Color.amber) }
        }.font(.system(size: 11)).foregroundStyle(Color(white: 0.74)).padding(.horizontal, 13).frame(height: 28)
    }

    var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 1) {
                    ForEach(lib.visible) { p in tile(p, height: 68, small: true).frame(width: 95).id(p.id) }
                }
            }.frame(height: 82).padding(.horizontal, 7)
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
                Button("Import photos…") { lib.sheet = .ingest }.disabled(lib.job != nil)
            }
        } else if let photo = lib.active {
            if single || full {
                HStack(spacing: 2) {
                    if lib.compare {
                        FrameView(engine: lib.viewer, photo: photo, edge: 2048, before: true)
                            .frame(maxWidth: .infinity).overlay(alignment: .topLeading) { Text("Before").padding(4).background(.black.opacity(0.6)) }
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
                }.padding(full ? 0 : 14)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 3)], spacing: 3) {
                            ForEach(lib.visible) { item in tile(item, height: size * 0.72).id(item.id) }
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
            if !small {
                HStack {
                    Text(item.name).truncationMode(.middle).lineLimit(1)
                    Spacer()
                    Text(String(repeating: "★", count: item.rating)).foregroundStyle(Color.amber)
                }.font(.caption).padding(.horizontal, 7).frame(height: 23)
            }
        }.padding(small ? 5 : 0)
        .background(Color(white: small ? (lib.current == item.id ? 0.94 : lib.selected.contains(item.id) ? 0.78 : 0.48) : (lib.selected.contains(item.id) ? 0.32 : 0.18)))
        .clipped()
        .overlay(Rectangle().strokeBorder(lib.selected.contains(item.id) ? Color.amber : .clear, lineWidth: lib.current == item.id ? 2 : 1))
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

    func handle(_ key: KeyPress) -> KeyPress.Result {
        guard lib.current != nil, lib.sheet == nil else { return .ignored }
        if key.modifiers.contains(.command) {
            if key.modifiers.contains(.shift) {
                switch key.characters.lowercased() {
                case "c": lib.copied = lib.active?.edits
                case "v": lib.paste()
                case "i": if lib.job == nil { lib.sheet = .ingest }
                case "e": if lib.job == nil { lib.sheet = .export }
                case "r": if let photo = lib.active { lib.commit(photo, Edits(), reset: true) }
                default: return .ignored
                }
                return .handled
            }
            guard key.characters == "a" else { return .ignored }
            lib.selected = Set(lib.visible.map(\.id))
        } else if key.key == .leftArrow { lib.step(-1) }
        else if key.key == .rightArrow { lib.step(1) }
        else if key.key == .space { if single { zoom.toggle() } else { lib.loupe = true } }
        else if key.key == .tab {
            sidebar = !(sidebar || inspector)
            inspector = sidebar
            if key.modifiers.contains(.shift) { strip = sidebar; header = sidebar }
        }
        else if key.key == .escape { full = false; lib.sampling = false; lib.cropTool = false; lib.compare = false; zoom = false }
        else if key.key == KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!)) { header.toggle() }
        else if key.key == KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!)) { strip.toggle() }
        else if key.key == KeyEquivalent(Character(UnicodeScalar(NSF7FunctionKey)!)) { sidebar.toggle() }
        else if key.key == KeyEquivalent(Character(UnicodeScalar(NSF8FunctionKey)!)) { inspector.toggle() }
        else if let value = Int(key.characters), (0...5).contains(value) { lib.change { $0.rating = value } }
        else {
            switch key.characters.lowercased() {
            case "g": lib.develop = false; lib.loupe = false; full = false
            case "e": lib.develop = false; lib.loupe = true
            case "d": lib.develop = true
            case "f": full.toggle()
            case "l": lights = (lights + 1) % 3
            case "j": lib.clipping.toggle()
            case "r": lib.develop = true; inspector = true; lib.cropTool.toggle()
            case "w": lib.develop = true; lib.sampling.toggle()
            case "v": lib.monochrome()
            case "y": lib.develop = true; lib.compare.toggle()
            case "z": if lib.develop { zoom.toggle() } else { lib.develop = true; zoom = true }
            case "\\": if single { lib.before.toggle(); lib.compare = false }
            case "p": lib.change { $0.flag = .pick }
            case "x": lib.change { $0.flag = .reject }
            case "u": lib.change { $0.flag = .none }
            default: return .ignored
            }
        }
        return .handled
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
