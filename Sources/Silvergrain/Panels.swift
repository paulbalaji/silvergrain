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
            VStack(alignment: .leading, spacing: 3) {
                TextField("Search photos, tags…", text: $lib.search).textFieldStyle(.plain).padding(6).background(Color.stage)
                if lib.develop {
                    Divider().padding(.vertical, 8)
                    PresetPanel(lib: lib)
                }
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
                HStack {
                    SectionTitle("Filters")
                    Spacer()
                    Button("Clear") { lib.clearFilters() }.buttonStyle(.plain).font(.caption)
                }
                Picker("Rating", selection: $lib.stars) {
                    Text(lib.exact ? "Unrated" : "Any rating").tag(0)
                    ForEach(1...5, id: \.self) { Text(lib.exact ? "\($0) ★" : "\($0) ★ and up").tag($0) }
                }.labelsHidden()
                Toggle("Exact rating", isOn: $lib.exact).font(.caption)
                Picker("Camera", selection: $lib.camera) {
                    Text("All cameras").tag("")
                    ForEach(lib.cameras, id: \.self) { Text($0) }
                }.labelsHidden()
                Picker("Credit", selection: $lib.credit) {
                    Text("All photographers").tag("")
                    ForEach(lib.credits, id: \.self) { Text($0) }
                }.labelsHidden()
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
    let lib: Library
    let photo: Photo

    private var edits: Edits { lib.previewPhoto(photo).edits }
    private var displayed: Photo {
        var item = lib.previewPhoto(photo)
        if lib.develop && lib.before { item.edits = Edits() }
        return item
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(photo.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) } label: {
                            Image(systemName: "folder")
                        }.help("Reveal in Finder")
                    }
                    Histogram(viewer: lib.viewer, photo: displayed).frame(height: 92)
                    if !photo.settings.isEmpty {
                        Text(photo.settings).lineLimit(1).minimumScaleFactor(0.82).monospacedDigit()
                    }
                    rating
                }.padding(11)

                if lib.develop { adjustments }
                heading("Metadata")
                VStack(alignment: .leading, spacing: 6) {
                    detail("Camera", photo.camera)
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
            .font(.system(size: 11)).controlSize(.small).buttonStyle(.plain)
        }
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
        VStack(alignment: .leading, spacing: 0) {
            heading("Develop").overlay(alignment: .trailing) {
                Button("Reset") { commit(Edits()) }.disabled(edits == Edits()).padding(.trailing, 11)
            }
            VStack(spacing: 4) {
                adjustment("Exposure", \.exposure, -4...4)
                adjustment("Contrast", \.contrast, 0.5...1.5)
                adjustment("Warmth", \.warmth, -4500...3500, digits: 0)
                adjustment("Tint", \.tintAmount, -150...150, digits: 0)
                adjustment("Vibrance", \.vibranceAmount, -1...1)
                adjustment("Saturation", \.saturation, 0...2)
            }.padding(11)
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    field("Crop")
                    Picker("Crop", selection: setting(\.crop)) {
                        ForEach(Crop.allCases, id: \.self) { Text($0.rawValue) }
                    }.labelsHidden()
                    Button { rotate(3) } label: { Image(systemName: "rotate.left") }.help("Rotate left")
                    Button { rotate(1) } label: { Image(systemName: "rotate.right") }.help("Rotate right")
                }
                if edits.crop != .original {
                    adjustment("Horizontal", \.centerX, 0...1)
                    adjustment("Vertical", \.centerY, 0...1)
                }
                if photo.correctable { Toggle("Lens correction", isOn: setting(\.lens)) }
            }.padding(11)
        }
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

    private func adjustment(_ title: String, _ key: WritableKeyPath<Edits, Double>,
                            _ range: ClosedRange<Double>, digits: Int = 2) -> some View {
        let value = Binding(get: { edits[keyPath: key] }, set: { amount in
            var staged = lib.previewPhoto(photo)
            staged.edits[keyPath: key] = amount
            lib.draft = staged
            lib.before = false
        })
        return HStack(spacing: 6) {
            field(title)
            Slider(value: value, in: range, onEditingChanged: { dragging in
                if !dragging { commit(edits) }
            }).accessibilityLabel(title).tint(Color(white: 0.56))
            Text(value.wrappedValue, format: .number.precision(.fractionLength(digits)))
                .monospacedDigit().frame(width: 39, alignment: .trailing)
                .foregroundStyle(value.wrappedValue == Edits()[keyPath: key] ? Color.secondary : .amber)
        }
        .frame(height: 20).contentShape(Rectangle())
        .simultaneousGesture(TapGesture(count: 2).onEnded { setting(key).wrappedValue = Edits()[keyPath: key] })
        .help("Double-click to reset \(title.lowercased())")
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
        lib.change([photo.id]) { $0.edits = updated }
    }
}

private extension Edits {
    var tintAmount: Double {
        get { tint ?? 0 }
        set { tint = newValue == 0 ? nil : newValue }
    }

    var vibranceAmount: Double {
        get { vibrance ?? 0 }
        set { vibrance = newValue == 0 ? nil : newValue }
    }
}
