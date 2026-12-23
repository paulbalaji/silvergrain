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

    var body: some View {
        GeometryReader { area in
            let width = min(max(1, area.size.width - 24), 1080)
            VStack(spacing: 1) {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                    Text("Find Originals").font(.system(size: 16, weight: .medium))
                    Spacer()
                    if lib.reviewingMoves {
                        Text("Originals  \(lib.possibleMoves.count)  ·  Candidates  \(lib.moveCandidates.count)")
                    } else {
                        Text("\(lib.selected.count) selected").foregroundStyle(.secondary).monospacedDigit()
                    }
                }.padding(.horizontal, 14).frame(height: 42).background(Color(white: 0.10))
                HStack(spacing: 1) {
                    if !lib.reviewingMoves {
                        ImportBrowser(folder: Binding(get: { folder }, set: { path in
                            if path != folder { clear(); folder = path }
                        }), title: "Folder").frame(width: max(210, width * 0.25))
                    }
                    VStack(spacing: 0) {
                        HStack {
                            if lib.reviewingMoves {
                                Text("Possible moves in tracked folders")
                            } else {
                                Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                            }
                            Spacer(minLength: 4)
                            if scan != nil {
                                Button("Stop", action: clear)
                            } else {
                                Button(lib.reviewingMoves ? "Check Again" : "Search Folder", action: search)
                                    .disabled(lib.job != nil || (!lib.reviewingMoves && lib.selected.isEmpty))
                            }
                        }.padding(.horizontal, 12).frame(height: 40).background(Color.panel)
                        review.frame(maxWidth: .infinity, maxHeight: .infinity)
                        if !results.isEmpty {
                            HStack {
                                Text("Verified  \(eligible.count)  ·  Originals  \(results.count)").monospacedDigit()
                                Spacer()
                                Button("All") { checked = eligible }.disabled(checked.count == eligible.count)
                                Button("None") { checked.removeAll() }.disabled(checked.isEmpty)
                            }.padding(.horizontal, 12).frame(height: 38).background(Color.panel)
                        }
                    }.background(Color.stage)
                }
                HStack {
                    Text("Reconnecting updates all virtual copies. Files stay in place.")
                        .foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Cancel") { lib.sheet = nil }.keyboardShortcut(.cancelAction)
                    Button("Reconnect \(checked.count)", action: confirm)
                        .buttonStyle(StudioButtonStyle(primary: true))
                        .disabled(checked.isEmpty || scan != nil || lib.job != nil)
                }.padding(.horizontal, 14).frame(height: 46).background(Color.panel)
            }
            .frame(width: width, height: min(max(1, area.size.height - 28), 680))
            .background(.black).border(.black).contentShape(Rectangle())
            .buttonStyle(StudioButtonStyle()).toggleStyle(StudioToggleStyle()).font(.system(size: 12))
            .position(x: area.size.width / 2, y: area.size.height / 2)
        }
        .onAppear { if lib.reviewingMoves { search() } }
        .onDisappear { scan?.cancel() }
    }

    @ViewBuilder private var review: some View {
        if scan != nil {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Checking selected originals and verifying matches…")
            }
        } else if let problem {
            Text(problem).foregroundStyle(Color.orange).padding()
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
        case .missing: ("Not found", "No matching file in this folder")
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
        eligible = []
        checked = []
        problem = nil
    }

    private func search() {
        clear()
        scan = Task { [folder] in
            defer { if !Task.isCancelled { scan = nil } }
            do {
                let matches: [FolderMatch]
                if lib.reviewingMoves {
                    matches = try await FolderRecovery.scan(lib.possibleMoves, candidates: lib.moveCandidates,
                                                            catalogue: lib.photos)
                } else {
                    matches = try await FolderRecovery.scan(lib.selection, in: folder, catalogue: lib.photos,
                                                            viewer: lib.worker)
                }
                try Task.checkCancellation()
                results = matches
                eligible = Set(matches.filter(\.canReconnect).map(\.photo.url))
                checked = eligible
                if matches.isEmpty { problem = "No selected originals to check." }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func confirm() {
        guard scan == nil, lib.job == nil else { return }
        let matches = results.filter { $0.canReconnect && checked.contains($0.photo.url) }
        guard !matches.isEmpty else { return }
        lib.sheet = nil
        lib.reconnect(matches)
    }
}
