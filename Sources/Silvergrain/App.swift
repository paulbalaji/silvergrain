import SwiftUI
import Grain

extension Color {
    static let amber = Color(red: 1, green: 0.69, blue: 0.32)
    static let panel = Color(white: 0.118)
    static let stage = Color(white: 0.074)
}

@main struct Silvergrain: App {
    @ViewState private var library: Library?
    private let startupError: String?

    init() {
        do {
            let root = ProcessInfo.processInfo.environment["SILVERGRAIN_HOME"].map { URL(fileURLWithPath: $0) }
                ?? URL.applicationSupportDirectory.appending(path: "Silvergrain")
            _library = State(initialValue: try Library(root: root))
            startupError = nil
        } catch { startupError = error.localizedDescription }
    }

    var body: some Scene {
        Window("Silvergrain", id: "main") {
            Group {
                if let library { Workspace(lib: library) }
                else { ContentUnavailableView("Catalogue unavailable", systemImage: "externaldrive.badge.xmark",
                                               description: Text(startupError ?? "")) }
            }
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
            Text(title).font(.system(size: 13, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .secondary)
                .padding(.horizontal, 13).frame(height: 42)
                .overlay(alignment: .bottom) { if active { Rectangle().fill(Color.amber).frame(height: 2) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(develop && lib.current == nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Image(systemName: "camera.aperture").font(.system(size: 20)).foregroundStyle(Color.amber)
                Text("Silvergrain").font(.system(size: 16, weight: .semibold)).padding(.leading, 7)
                Spacer()
                module("Library", develop: false).help("Grid (G)")
                module("Develop", develop: true).help("Develop (D)")
                Divider().frame(height: 16).padding(.horizontal, 14)
                HStack(spacing: 18) {
                    Button { lib.sheet = .ingest } label: { Label("Import", systemImage: "square.and.arrow.down") }
                        .disabled(lib.job != nil)
                    Button { lib.sheet = .export } label: { Label("Export", systemImage: "square.and.arrow.up") }
                        .disabled(lib.current == nil || lib.job != nil)
                }.buttonStyle(.plain).font(.system(size: 12, weight: .medium))
            }.padding(.horizontal, 16).frame(height: 42).background(Color(white: 0.095))
            Divider()
            HStack(spacing: 0) {
                if sidebar { Sidebar(lib: lib).frame(width: 195); Divider() }
                VStack(spacing: 0) {
                    HStack {
                        Button { sidebar.toggle() } label: { Image(systemName: "sidebar.left") }
                            .buttonStyle(.plain).help("Toggle left panel")
                        Text(lib.scope.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text("\(lib.visible.count)").foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        if !lib.develop {
                            Picker("Sort", selection: $lib.ordering) {
                                ForEach(Ordering.allCases, id: \.self) { Text($0.rawValue) }
                            }.labelsHidden().frame(width: 134)
                            Slider(value: $size, in: 130...330).frame(width: 78).help("Thumbnail size")
                        } else {
                            Text(lib.active?.name ?? "").font(.caption).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button(zoom ? "Fit" : "2×") { zoom.toggle() }.help("Zoom preview (Z)")
                            Button(lib.before ? "Show edits" : "Original") { lib.before.toggle() }
                            Button { strip.toggle() } label: { Image(systemName: "film") }.help("Toggle filmstrip")
                        }
                        Button { inspector.toggle() } label: { Image(systemName: "sidebar.right") }
                            .buttonStyle(.plain).help("Toggle right panel")

                    }.controlSize(.small).padding(.horizontal, 12).frame(height: 32).background(Color(white: 0.145))
                    Divider()
                    ZStack { stage }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle()).focusable().focusEffectDisabled().focused($browsing)
                        .simultaneousGesture(TapGesture().onEnded { browsing = true })
                        .onKeyPress { key in handle(key) }
                        .onAppear { browsing = true }
                        .onChange(of: lib.develop) { browsing = true }
                        .onChange(of: lib.scope) { browsing = true }
                }.background(Color.stage)
                if inspector, let photo = lib.active {
                    Divider()
                    Inspector(lib: lib, photo: photo).frame(width: 272)
                }
            }
            Divider()
            HStack {
                if let job = lib.job {
                    ProgressView().controlSize(.small)
                    Button("Stop") { job.cancel() }.controlSize(.small)
                }
                Text(lib.status).lineLimit(1)
                Spacer()
                if lib.current != nil {
                    Text("P  Pick     X  Reject     U  Clear     0–5  Rate     Space  View     F  Panels").lineLimit(1)
                    Divider().frame(height: 12)
                    Text("\(lib.selected.count) selected").monospacedDigit()
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 24)
        }
        .background(Color.panel)
        .onAppear { lib.loadPresets(); lib.undo = undo }
        .onChange(of: undo) { lib.undo = undo }
        .sheet(item: $lib.sheet, onDismiss: { browsing = true }) { sheet in
            Dialog(lib: lib, sheet: sheet)
        }
        .alert("Silvergrain", isPresented: Binding(get: { lib.error != nil }, set: { if !$0 { lib.error = nil } })) {
            Button("OK") { lib.error = nil }
        } message: { Text(lib.error ?? "") }
    }

    @ViewBuilder var stage: some View {
        if lib.photos.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "rectangle.stack").font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
                Text("Empty catalogue").font(.system(size: 17, weight: .medium))
                Text("Reference a folder or copy from a card.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).lineSpacing(3)
                Button("Import photos…") { lib.sheet = .ingest }
                    .controlSize(.regular).disabled(lib.job != nil)
            }
        } else if let photo = lib.active {
            if lib.develop {
                VStack(spacing: 0) {
                    let frame = FrameView(engine: lib.viewer, photo: lib.previewPhoto(photo), edge: 2048, before: lib.before)
                    Group {
                        if zoom {
                            GeometryReader { geo in
                                ScrollView([.horizontal, .vertical]) {
                                    frame.frame(width: geo.size.width * 2, height: geo.size.height * 2)
                                }.defaultScrollAnchor(.center)
                            }
                        } else {
                            frame.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .onTapGesture(count: 2) { zoom.toggle() }
                    if strip {
                        Divider()
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 3) {
                                    ForEach(lib.visible) { p in tile(p, height: 74).frame(width: 108).id(p.id) }
                                }.padding(4)
                            }.frame(height: 84)
                            .onChange(of: lib.current, initial: true) { _, id in
                                if let id { proxy.scrollTo(id, anchor: .center) }
                            }
                        }
                    }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 3)], spacing: 3) {
                            ForEach(lib.visible) { item in tile(item, height: size * 0.72).id(item.id) }
                        }.padding(5)
                    }
                    .onChange(of: lib.current, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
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

    func tile(_ item: Photo, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            FrameView(engine: lib.viewer, photo: item, edge: 640)
                .frame(maxWidth: .infinity).frame(height: height)
                .overlay(alignment: .topLeading) {
                    if item.flag != .none {
                        Image(systemName: item.flag == .pick ? "flag.fill" : "xmark.circle.fill")
                            .font(.caption).padding(4).background(.black.opacity(0.7)).padding(3)
                    }
                }
            if !lib.develop {
                HStack {
                    Text(item.name).truncationMode(.middle).lineLimit(1)
                    Spacer()
                    Text(String(repeating: "★", count: item.rating)).foregroundStyle(Color.amber)
                }.font(.caption).padding(.horizontal, 7).frame(height: 23)
            }
        }.background(lib.selected.contains(item.id) ? Color(white: 0.24) : Color.panel)
        .clipped()
        .overlay(Rectangle().strokeBorder(lib.selected.contains(item.id) ? Color.amber : .clear, lineWidth: lib.current == item.id ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { lib.select(item); lib.develop = true }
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
            guard key.characters == "a" else { return .ignored }
            lib.selected = Set(lib.visible.map(\.id))
        } else if key.key == .leftArrow { lib.step(-1) }
        else if key.key == .rightArrow { lib.step(1) }
        else if key.key == .space { lib.develop.toggle() }
        else if let value = Int(key.characters), (0...5).contains(value) { lib.change { $0.rating = value } }
        else {
            switch key.characters.lowercased() {
            case "g": lib.develop = false
            case "d": lib.develop = true
            case "f": sidebar = !(sidebar || inspector); inspector = sidebar
            case "z": if lib.develop { zoom.toggle() } else { lib.develop = true; zoom = true }
            case "b": if lib.develop { lib.before.toggle() }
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
    @ViewState private var frame: CGImage?
    @ViewState private var failed = false
    @ViewState private var showing = ""

    var body: some View {
        Group {
            if failed { Label("Unavailable", systemImage: "exclamationmark.triangle") }
            else if let frame, showing == photo.id {
                Image(decorative: frame, scale: 1).resizable().scaledToFit()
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
