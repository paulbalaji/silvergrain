import SwiftUI

/// A single-level browser. Only an explicit choice writes the binding, even
/// when the photographer chooses the directory already on screen.
struct ImportBrowser: View {
    @Binding var folder: URL
    let title: String

    @ViewState private var history = [URL]()
    @ViewState private var volumes = [BrowserPlace]()
    @ViewState private var children = [BrowserPlace]()
    @ViewState private var displayed: URL?
    @ViewState private var location = ""
    @ViewState private var problem: String?
    @ViewState private var loading: Task<Void, Never>?
    @ViewState private var revision = 0
    @FocusState private var editingPath: Bool

    private let notifications = NSWorkspace.shared.notificationCenter

    init(folder: Binding<URL>, title: String) {
        _folder = folder
        self.title = title
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                SectionTitle(title)
                Spacer(minLength: 2)
                tool("Back", "chevron.left") {
                    if let last = history.last { browse(last, .back) }
                }.disabled(history.isEmpty)
                tool("Parent folder", "arrow.up") { browse(folder.deletingLastPathComponent()) }
                    .disabled(folder.path == "/")
                tool("Refresh folders", "arrow.clockwise") { refresh() }
            }.padding(.horizontal, 9).frame(height: 32)

            Divider()
            Button { browse(folder) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                    Text(folder.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text("Use").font(.system(size: 11, weight: .medium))
                }
            }
            .buttonStyle(StudioMenuRowStyle()).background(Color.white.opacity(0.1))
            .accessibilityLabel("Select current \(title.lowercased()) folder, \(folder.path)")
            .help(folder.path)

            HStack(spacing: 2) {
                TextField("Go to folder", text: $location)
                    .textFieldStyle(StudioFieldStyle()).focused($editingPath)
                    .accessibilityLabel("Go to \(title.lowercased()) folder")
                    .onSubmit { go() }
                    .submitScope()
                tool("Go to folder", "arrow.right") { go() }
            }.padding(.horizontal, 7).padding(.vertical, 6)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let problem { message(problem) }
                    group("Places", BrowserPlace.places)
                    if !volumes.isEmpty { group("Volumes", volumes) }
                    heading("Folders")
                    if loading != nil {
                        message("Reading folders…")
                    } else if children.isEmpty && problem == nil {
                        message("No subfolders. Select the current folder above or go up one level.")
                    }
                    ForEach(children) { row($0) }
                }.padding(.bottom, 6)
            }.id(displayed)

            Divider()
            Button("Choose other folder…") { choose() }
                .buttonStyle(StudioButtonStyle()).padding(.vertical, 8)
                .help("Use the macOS folder chooser to grant access or create a folder.")
        }
        .frame(idealWidth: 220, maxHeight: .infinity).background(Color.panel)
        .task(id: revision) {
            let mounted = await BrowserPlace.mounted()
            if !Task.isCancelled { volumes = mounted }
        }
        .onChange(of: folder, initial: true) {
            if folder != displayed { browse(folder, .refresh) }
        }
        .onReceive(notifications.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
        .onDisappear {
            loading?.cancel()
            loading = nil
        }
    }

    private func tool(_ name: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }

    private func heading(_ name: String) -> some View {
        Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).frame(height: 24).accessibilityAddTraits(.isHeader)
    }

    private func group(_ name: String, _ entries: [BrowserPlace]) -> some View {
        Group {
            heading(name)
            ForEach(entries) { row($0) }
            Divider().padding(.vertical, 4)
        }
    }

    private func row(_ place: BrowserPlace) -> some View {
        Button { browse(place.url) } label: {
            HStack(spacing: 6) {
                Image(systemName: place.icon).frame(width: 15).foregroundStyle(.secondary)
                Text(place.name).lineLimit(1).truncationMode(.middle)
            }
        }.buttonStyle(StudioMenuRowStyle()).help(place.url.path)
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func refresh() {
        revision += 1
        browse(folder, .refresh)
    }

    private func go() {
        guard !location.isEmpty else { return }
        let path = (location as NSString).expandingTildeInPath
        browse(URL(fileURLWithPath: path, isDirectory: true, relativeTo: folder).absoluteURL.standardizedFileURL)
    }

    private enum Navigation { case select, back, refresh }

    private func browse(_ url: URL, _ navigation: Navigation = .select) {
        loading?.cancel()
        problem = nil
        if navigation == .refresh {
            location = url.path
            children = []
        }
        editingPath = false
        loading = Task {
            defer { if !Task.isCancelled { loading = nil } }
            do {
                let entries = try await BrowserPlace.folders(in: url)
                try Task.checkCancellation()
                if navigation == .back { _ = history.popLast() }
                if navigation == .select && folder.path != url.path { history.append(folder) }
                children = entries
                location = url.path
                displayed = url
                if navigation != .refresh { folder = url }
            } catch {
                guard !Task.isCancelled else { return }
                problem = "Can’t open \(url.lastPathComponent). Check the path or use Choose other folder to grant access."
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.begin { response in
            if response == .OK, let url = panel.url { browse(url) }
        }
    }
}

private struct BrowserPlace: Identifiable, Sendable {
    let url: URL
    let name: String
    let icon: String
    var id: URL { url }

    static let places = [
        BrowserPlace(url: .picturesDirectory, name: "Pictures", icon: "photo.on.rectangle"),
        BrowserPlace(url: .homeDirectory, name: "Home", icon: "house"),
        BrowserPlace(url: .downloadsDirectory, name: "Downloads", icon: "arrow.down.circle")
    ]

    static func mounted() async -> [BrowserPlace] {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey]
        let roots = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                         options: .skipHiddenVolumes) ?? []
        return roots.map { url in
            let info = try? url.resourceValues(forKeys: keys)
            let removable = info?.volumeIsRemovable == true || info?.volumeIsEjectable == true
            return BrowserPlace(url: url, name: info?.volumeLocalizedName ?? url.lastPathComponent,
                                icon: removable ? "sdcard" : "externaldrive")
        }
    }

    static func folders(in url: URL) async throws -> [BrowserPlace] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]
        let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
                                                                options: .skipsHiddenFiles)
        return try items.compactMap { item -> BrowserPlace? in
            try Task.checkCancellation()
            guard let info = try? item.resourceValues(forKeys: keys),
                  info.isDirectory == true, info.isPackage != true else { return nil }
            return BrowserPlace(url: item, name: item.lastPathComponent, icon: "folder")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
