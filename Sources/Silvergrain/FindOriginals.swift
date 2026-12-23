import Grain
import SwiftUI

struct FindOriginals: View {
    let lib: Library
    @ViewState private var folder = URL.picturesDirectory
    @ViewState private var scan: Task<Void, Never>?
    @ViewState private var problem: String?
    @ViewState private var results = [FolderMatch]()
    @ViewState private var eligible = Set<URL>()
    @ViewState private var checked = Set<URL>()
    @ViewState private var choices = MoveChoices()
    @ViewState private var choseDestination = false
    @ViewState private var relocation: FolderRelocation?

    private var locating: Bool { lib.locatingFolder != nil }
    private var canSearch: Bool {
        if locating { return choseDestination }
        return lib.reviewingMoves || !lib.selected.isEmpty
    }

    private var canConfirm: Bool {
        guard lib.sheet == .findOriginals, scan == nil, lib.job == nil else { return false }
        if let root = lib.locatingFolder {
            guard let relocation, relocation.source.path == root.path else { return false }
            return relocation.matches.isEmpty || !checked.isEmpty
        }
        return !results.isEmpty && !checked.isEmpty
    }

    var body: some View {
        GeometryReader { area in
            let width = min(max(1, area.size.width - 24), 1080)
            VStack(spacing: 1) {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                    Text(locating ? "Locate Folder" : "Find Originals").font(.system(size: 16, weight: .medium))
                    Spacer()
                    if locating {
                        if let relocation {
                            Text("Originals  \(results.count)  ·  Folders  \(relocation.folderCount)").monospacedDigit()
                                .help("Distinct folders containing catalogued originals, including nested folders")
                        }
                    } else if lib.reviewingMoves {
                        Text("Originals  \(lib.possibleMoves.count)").monospacedDigit()
                    } else {
                        Text("\(lib.selected.count) selected").foregroundStyle(.secondary).monospacedDigit()
                    }
                }.padding(.horizontal, 14).frame(height: 42).background(Color(white: 0.10))
                HStack(spacing: 1) {
                    if !lib.reviewingMoves {
                        ImportBrowser(folder: Binding(get: { folder }, set: { path in
                            if path != folder { clear(); folder = path }
                            choseDestination = true
                        }), title: locating ? "New location" : "Folder").frame(width: max(210, width * 0.25))
                    }
                    VStack(spacing: 0) {
                        searchBar
                        review.frame(maxWidth: .infinity, maxHeight: .infinity)
                        if !results.isEmpty {
                            HStack {
                                if locating || lib.reviewingMoves {
                                    Text("Verified  \(eligible.count)  ·  Checked  \(checked.count)  ·  Keeping old paths  \(results.count - checked.count)")
                                        .lineLimit(1).minimumScaleFactor(0.85)
                                } else {
                                    Text("Verified  \(eligible.count)  ·  Originals  \(results.count)")
                                }
                                Spacer()
                                Button("All") { checked = eligible }.disabled(checked.count == eligible.count)
                                Button("None") { checked.removeAll() }.disabled(checked.isEmpty)
                            }.monospacedDigit().padding(.horizontal, 12).frame(height: 38).background(Color.panel)
                        }
                    }.background(Color.stage)
                }
                actions
            }
            .frame(width: width, height: min(max(1, area.size.height - 28), 680))
            .background(.black).border(.black).contentShape(Rectangle())
            .buttonStyle(StudioButtonStyle()).toggleStyle(StudioToggleStyle()).font(.system(size: 12))
            .position(x: area.size.width / 2, y: area.size.height / 2)
        }
        .onAppear { if lib.reviewingMoves { search() } }
        .onDisappear { scan?.cancel() }
    }

    private var searchBar: some View {
        HStack {
            if let root = lib.locatingFolder {
                VStack(alignment: .leading, spacing: 5) {
                    path("Current", root.path)
                    path("Proposed", choseDestination ? (relocation?.destination ?? folder).path : "Choose a new folder")
                }
            } else if lib.reviewingMoves {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Possible moves in tracked folders")
                    Text("Select new or changed matches after each rescan.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
            }
            Spacer(minLength: 4)
            if scan != nil {
                Button("Stop", action: clear)
            } else {
                Button(lib.reviewingMoves ? "Check Again" : "Search Folder", action: search)
                    .fixedSize()
                    .disabled(lib.job != nil || !canSearch)
            }
        }.padding(.horizontal, 12).frame(height: locating ? 56 : 40).background(Color.panel)
    }

    private func path(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).frame(width: 58, alignment: .leading).foregroundStyle(.secondary)
            Text(value).lineLimit(1).truncationMode(.middle).help(value)
        }.accessibilityElement(children: .combine)
    }

    private var actions: some View {
        HStack {
            if locating {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Only this folder’s tracking changes. Files stay in place.").fontWeight(.medium)
                    Text("Unchecked and unresolved originals keep their old paths.").foregroundStyle(.secondary)
                }
            } else {
                Text("Reconnecting updates all virtual copies. Files stay in place.")
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(locating ? "Update Folder" : "Reconnect \(results.isEmpty ? 0 : checked.count)", action: confirm)
                .buttonStyle(StudioButtonStyle(primary: true)).disabled(!canConfirm)
        }.padding(.horizontal, 14).frame(height: locating ? 54 : 46).background(Color.panel)
    }

    @ViewBuilder private var review: some View {
        if scan != nil {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                if lib.reviewingMoves {
                    Text("Checking tracked folders for matching originals…")
                } else {
                    Text(locating ? "Verifying originals in the new folder…" : "Checking selected originals and verifying matches…")
                }
            }
        } else if let problem {
            Text(problem).foregroundStyle(Color.orange).padding()
        } else if let relocation, relocation.matches.isEmpty {
            VStack(spacing: 7) {
                Text("No catalogued originals in this folder.").fontWeight(.medium)
                Text("Update Folder to track the new location without reconnecting photos.")
                    .foregroundStyle(.secondary)
            }.multilineTextAlignment(.center).padding()
        } else if results.isEmpty {
            VStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 28))
                Text(lib.reviewingMoves ? "Click Check Again to verify possible moves." : "Choose a folder, then click Search Folder.").fontWeight(.medium)
                Text("Review matches before updating the catalogue.").foregroundStyle(.secondary)
            }.multilineTextAlignment(.center).padding()
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(results, id: \.photo.url) { item in
                        row(item)
                        Divider()
                    }
                }
            }
        }
    }

    private func row(_ item: FolderMatch) -> some View {
        let source = item.photo.url
        let info: (status: String, detail: String) = switch item.status {
        case .online: ("Online", "Original already connected")
        case .matched: ("Verified", "→ " + (item.candidates.first?.path ?? ""))
        case .ambiguous: ("Ambiguous", item.candidates.count == 1
                          ? "Several originals match one file. Use Locate Original…"
                          : "Several files match. Use Locate Original… to choose one.")
        case .missing: ("Not found", lib.reviewingMoves ? "No matching file in tracked folders" : "No matching file in this folder")
        case .occupied: ("In use", "Another original already uses this file.")
        case .unreadable: ("Unreadable", "Check access to the drive and folder.")
        }
        let paths = (["Original  " + source.path] + item.candidates.map { "Found  " + $0.path }).joined(separator: "\n")
        let details = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(source.path).fontWeight(.medium)
                Text(info.detail).foregroundStyle(.secondary)
            }.lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(info.status).font(.system(size: 11)).fixedSize()
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        return Group {
            if item.canReconnect {
                Toggle(isOn: Binding(get: { checked.contains(source) }, set: { enabled in
                    if enabled { checked.insert(source) } else { checked.remove(source) }
                })) { details }
            } else {
                details.padding(.leading, 19).accessibilityElement(children: .ignore)
            }
        }
        .accessibilityLabel("\(info.status), \(paths)").accessibilityHint(item.canReconnect ? "" : info.detail)
        .help(paths)
        .padding(.horizontal, 12).frame(height: 49)
        .background(checked.contains(source) ? Color(white: 0.19) : Color.clear)
    }

    private func clear() {
        scan?.cancel()
        scan = nil
        results = []
        relocation = nil
        eligible = []
        // Retry against the last successful review, even after Stop or an
        // unreadable volume. No rows can be committed while results are empty.
        if !lib.reviewingMoves { checked = [] }
        problem = nil
    }

    private func search() {
        guard lib.sheet == .findOriginals, canSearch, lib.job == nil else { return }
        clear()
        scan = Task { [folder, root = lib.locatingFolder, moves = lib.reviewingMoves] in
            defer { if !Task.isCancelled { scan = nil } }
            do {
                try Task.checkCancellation()
                guard lib.sheet == .findOriginals else { return }
                let matches: [FolderMatch]
                var review: FolderRelocation?
                if let root {
                    let found = try await FolderRelocation.scan(from: root, to: folder, catalogue: lib.photos,
                                                                viewer: lib.worker)
                    review = found
                    matches = found.matches
                } else if moves {
                    matches = try await FolderRecovery.reviewMoves(lib.possibleMoves, roots: lib.trackedFolders,
                                                                   catalogue: lib.photos, viewer: lib.worker)
                } else {
                    matches = try await FolderRecovery.scan(lib.selection, in: folder, catalogue: lib.photos,
                                                            viewer: lib.worker)
                }
                try Task.checkCancellation()
                guard lib.sheet == .findOriginals, lib.reviewingMoves == moves, lib.locatingFolder == root else { return }
                relocation = review
                results = matches
                eligible = Set(matches.filter(\.canReconnect).map(\.photo.url))
                checked = moves ? choices.update(matches, checked: checked) : eligible
                if matches.isEmpty && root == nil {
                    problem = moves ? "No moves found in tracked folders." : "No selected originals to check."
                }
            } catch {
                if !Task.isCancelled && lib.sheet == .findOriginals { problem = error.localizedDescription }
            }
        }
    }

    private func confirm() {
        guard canConfirm else { return }
        let matches = results.filter { $0.canReconnect && checked.contains($0.photo.url) }
        if locating {
            guard let relocation, relocation.matches.isEmpty || !matches.isEmpty else { return }
            lib.sheet = nil
            lib.relocateFolder(relocation, selected: matches)
            return
        }
        guard !matches.isEmpty else { return }
        lib.sheet = nil
        lib.reconnect(matches)
    }
}
