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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                TextField("Search photos, tags…", text: $lib.search).textFieldStyle(.roundedBorder)
                SectionTitle("Library").padding(.top, 16)
                row(.all, "square.grid.2x2")
                row(.picks, "flag")
                row(.rejects, "xmark.circle")
                row(.duplicates, "square.on.square")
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
                ForEach(lib.albums, id: \.self) { name in row(.album(name), "rectangle.stack") }
                Divider().padding(.vertical, 9)
                HStack {
                    SectionTitle("Filters")
                    Spacer()
                    Button("Clear") { lib.clearFilters() }.buttonStyle(.plain).font(.caption)
                }
                Picker("Rating", selection: $lib.stars) {
                    Text("Any rating").tag(0)
                    ForEach(1...5, id: \.self) { Text("\($0) ★ and up").tag($0) }
                }.labelsHidden()
                Picker("Camera", selection: $lib.camera) {
                    Text("All cameras").tag("")
                    ForEach(lib.cameras, id: \.self) { Text($0) }
                }.labelsHidden()
                Picker("Credit", selection: $lib.credit) {
                    Text("All photographers").tag("")
                    ForEach(lib.credits, id: \.self) { Text($0) }
                }.labelsHidden()
            }.padding(14)
        }
    }

    func row(_ scope: Scope, _ symbol: String) -> some View {
        Button { lib.scope = scope } label: {
            HStack {
                Image(systemName: symbol).frame(width: 18)
                Text(scope.title).lineLimit(1)
                Spacer()
            }.padding(7).contentShape(Rectangle())
                .background(lib.scope == scope ? Color.amber.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(lib.scope == scope ? Color.amber : .primary)
        }.buttonStyle(.plain)
    }
}

struct Inspector: View {
    let lib: Library
    let photo: Photo
    @ViewState private var edits = Edits()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(photo.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) } label: {
                        Image(systemName: "folder")
                    }.buttonStyle(.plain).help("Reveal in Finder")
                }
                HStack(spacing: 7) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            lib.change { $0.rating = photo.rating == star ? 0 : star }
                        } label: {
                            Image(systemName: star <= photo.rating ? "star.fill" : "star")
                                .foregroundStyle(star <= photo.rating ? Color.amber : .secondary)
                        }
                    }
                    Spacer()
                    Button { lib.change { $0.flag = photo.flag == .pick ? .none : .pick } } label: {
                        Image(systemName: photo.flag == .pick ? "flag.fill" : "flag")
                    }.help("Pick")
                    Button { lib.change { $0.flag = photo.flag == .reject ? .none : .reject } } label: {
                        Image(systemName: photo.flag == .reject ? "xmark.circle.fill" : "xmark.circle")
                    }.help("Reject")
                }.font(.title3).buttonStyle(.plain)
                Divider()
                if lib.develop {
                    HStack {
                        SectionTitle("Develop")
                        Spacer()
                        Button("Reset") { edits = Edits(); commit() }.controlSize(.small)
                    }
                    adjustment("Exposure", $edits.exposure, -4...4)
                    adjustment("Contrast", $edits.contrast, 0.5...1.5)
                    adjustment("Saturation", $edits.saturation, 0...2)
                    adjustment("Warmth", $edits.warmth, -2500...2500)
                    HStack {
                        Picker("Crop", selection: $edits.crop) {
                            ForEach(Crop.allCases, id: \.self) { Text($0.rawValue) }
                        }.onChange(of: edits.crop) { commit() }
                        Button { edits.turns = (edits.turns + 1) % 4; commit() } label: { Image(systemName: "rotate.right") }
                    }
                    if edits.crop != .original {
                        adjustment("Horizontal", $edits.centerX, 0...1)
                        adjustment("Vertical", $edits.centerY, 0...1)
                    }
                    if photo.correctable {
                        Toggle("Lens correction", isOn: $edits.lens).onChange(of: edits.lens) { commit() }
                    }
                    Divider()
                }
                SectionTitle("Details")
                Group {
                    if !photo.camera.isEmpty { Text(photo.camera).fontWeight(.medium) }
                    if !photo.lens.isEmpty { Text(photo.lens) }
                    if !photo.settings.isEmpty { Text(photo.settings) }
                    if !photo.capture.isEmpty { Text(photo.capture) }
                    Text("\(photo.width) × \(photo.height)  ·  \(photo.format)")
                    Button { lib.sheet = .credit } label: {
                        Label(photo.photographer.isEmpty ? "Set photographer…" : photo.photographer, systemImage: "person")
                    }
                    .buttonStyle(.link).help("Edit photographer for selection")
                    Text(photo.url.deletingLastPathComponent().path).foregroundStyle(.secondary).textSelection(.enabled)
                }.font(.callout)
                Divider()
                SectionTitle("Analysis")
                Text("Sharpness  \(photo.focus, specifier: "%.1f")").monospacedDigit()
                    .help("Edge variance. Compare similar scenes at the same scale.")
                if lib.duplicates.contains(photo.digest) {
                    Label("Identical file in library", systemImage: "square.on.square").foregroundStyle(Color.amber)
                }
                if !photo.tags.isEmpty {
                    Text(photo.tags.joined(separator: "  ·  ")).foregroundStyle(.secondary)
                }
            }.padding(16)
        }
        .onChange(of: photo.id, initial: true) { lib.draft = nil; edits = photo.edits }
        .onChange(of: edits) {
            if edits != photo.edits {
                var staged = photo
                staged.edits = edits
                lib.draft = staged
                lib.before = false
            } else { lib.draft = nil }
        }
        .onDisappear { lib.draft = nil }
    }

    func adjustment(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit()
            }.font(.caption)
            Slider(value: value, in: range) { editing in if !editing { commit() } }
                .controlSize(.small)
        }
    }

    func commit() {
        guard edits != photo.edits else { return }
        lib.draft = nil
        lib.change([photo.id]) { $0.edits = edits }
        lib.before = false
    }
}
