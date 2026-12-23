import Grain
import ImageIO
import SwiftUI

@MainActor @Observable
final class ImportSelection {
    private(set) var files = [URL]()
    private(set) var scanning = false
    private(set) var error: String?
    private(set) var sourceCount = 0
    fileprivate private(set) var previews = ImportPreviews()

    // Check all / none stays constant time even on a full card. Only materialise
    // a filtered array when the import starts, in the scanner's stable order.
    private var included = true
    private var exceptions = Set<URL>()
    @ObservationIgnored private var task: Task<Void, Never>?

    var selectedCount: Int { included ? files.count - exceptions.count : exceptions.count }
    var selectedFiles: [URL] {
        if exceptions.isEmpty { return included ? files : [] }
        return files.filter { isSelected($0) }
    }

    func isSelected(_ url: URL) -> Bool { included != exceptions.contains(url) }

    func toggle(_ url: URL) {
        if !exceptions.insert(url).inserted { exceptions.remove(url) }
    }

    func selectAll(_ enabled: Bool) {
        included = enabled
        exceptions.removeAll()
    }

    func cancel() {
        task?.cancel()
        task = nil
        if scanning { error = "Scan stopped." }
        scanning = false
    }

    deinit { task?.cancel() }

    private func reset(sourceCount: Int) {
        cancel()
        files = []
        error = nil
        previews = ImportPreviews()
        selectAll(true)
        self.sourceCount = sourceCount
    }

    // A tracked-folder review is a fixed list of files. Never expand a path
    // into new descendants if it has become a directory since the scan.
    func review(_ additions: [URL], folderCount: Int) {
        reset(sourceCount: folderCount)
        var seen = Set<URL>()
        files = additions.filter { seen.insert($0).inserted }
    }

    func scan(_ roots: [URL]) {
        reset(sourceCount: roots.count)
        guard !roots.isEmpty else { return }
        guard roots.allSatisfy(\.isFileURL) else {
            error = "Choose local files or folders."
            return
        }
        scanning = true
        task = Task { [weak self] in
            do {
                let found = try await Self.discover(roots)
                try Task.checkCancellation()
                self?.files = found
            } catch {
                guard !Task.isCancelled else { return }
                self?.error = error.localizedDescription
            }
            self?.scanning = false
        }
    }

    // File discovery never writes a catalogue or builds developed previews.
    private nonisolated static let scanner = Imaging(previews: .temporaryDirectory)

    private nonisolated static func discover(_ roots: [URL]) async throws -> [URL] {
        try Task.checkCancellation()
        return try await scanner.files(in: roots)
    }
}

// A single decoder bounds simultaneous reads from a card. A new scan gets a
// new cache, since two cards can mount at exactly the same path.
private actor ImportPreviews {
    private let images = NSCache<NSURL, CGImage>()

    init() {
        images.countLimit = 128
        images.totalCostLimit = 32 * 1024 * 1024
    }

    func thumbnail(_ url: URL) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let image = images.object(forKey: url as NSURL) { return image }
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary), !Task.isCancelled else { return nil }
            images.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
            return image
        }
    }
}

struct ImportGrid: View {
    let selection: ImportSelection

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("\(selection.selectedCount) of \(selection.files.count) selected")
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                if selection.sourceCount > 1 {
                    ViewThatFits {
                        Text("·  \(selection.sourceCount) sources").foregroundStyle(.secondary)
                        EmptyView()
                    }
                }
                Spacer(minLength: 0)
                Button("All") { selection.selectAll(true) }
                    .disabled(selection.selectedCount == selection.files.count)
                    .help("Select all photos")
                Button("None") { selection.selectAll(false) }
                    .disabled(selection.selectedCount == 0)
                    .help("Deselect all photos")
            }
            .buttonStyle(StudioButtonStyle()).padding(7).background(Color(white: 0.18))
            Group {
                if selection.scanning {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Scanning photos…")
                        Button("Stop") { selection.cancel() }.buttonStyle(StudioButtonStyle())
                    }
                } else if let error = selection.error {
                    Text(error).lineLimit(4).help(error).padding()
                } else if selection.files.isEmpty {
                    Text(selection.sourceCount == 0 ? "Choose files or folders to preview photos." : "No supported photos found.")
                        .foregroundStyle(.secondary).padding()
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 4)], spacing: 4) {
                            ForEach(selection.files, id: \.self) { url in
                                ImportTile(url: url, selection: selection)
                            }
                        }.padding(5)
                    }.id(ObjectIdentifier(selection.previews))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.system(size: 11.5)).background(Color(white: 0.105)).border(.black.opacity(0.75))
    }
}

private struct ImportTile: View {
    let url: URL
    let selection: ImportSelection
    @ViewState private var image: CGImage?
    @ViewState private var failed = false

    var body: some View {
        let checked = selection.isSelected(url)
        Button { selection.toggle(url) } label: {
            VStack(spacing: 0) {
                Color(white: 0.13).aspectRatio(1.5, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                                .opacity(checked ? 1 : 0.45)
                        } else {
                            Image(systemName: failed ? "exclamationmark.triangle" : "photo")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 14)).foregroundStyle(.white)
                            .padding(3).background(.black.opacity(0.7)).padding(4)
                    }
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 5).frame(maxWidth: .infinity).frame(height: 23)
            }
            .background(Color(white: checked ? 0.27 : 0.17)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(url.lastPathComponent)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .help(failed ? "Preview unavailable · \(url.path)" : url.path)
        .task(id: url) {
            let preview = await selection.previews.thumbnail(url)
            guard !Task.isCancelled else { return }
            image = preview
            failed = preview == nil
        }
        .onDisappear { image = nil }
    }
}
