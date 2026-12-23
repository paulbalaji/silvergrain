import Foundation
import Grain

extension Library {
    var canUpdateOriginals: Bool { job == nil && !presenting && draft == nil }

    func startMonitoring() {
        stopMonitoring()
        newPhotos = []
        possibleMoves = []
        moveCandidates = []
        offlineFolders = []
        guard !photos.isEmpty || !trackedFolders.isEmpty else { return }
        monitor = OriginalMonitor(self)
        monitor?.request()
    }

    func stopMonitoring() {
        monitor?.stop()
        monitor = nil
    }
}

@MainActor final class OriginalMonitor {
    private weak var library: Library?
    private let audit: OriginalAudit
    let discovery: FolderDiscovery
    private var folderTask: Task<Void, Never>?
    private var pendingDiscovery = false
    private var events: FolderEvents?
    private var task: Task<Void, Never>?
    private var pending = false
    private var force = false

    init(_ library: Library) {
        self.library = library
        discovery = FolderDiscovery(excluding: library.catalogue.previews)
        audit = OriginalAudit(cache: library.catalogue.previews, project: library.catalogue.projectURL)
        watchFolders()
    }

    func watchFolders() {
        guard let library else { return }
        let folders = Set(library.photos.lazy.map { $0.url.deletingLastPathComponent() })
        events = FolderEvents(folders: folders, trees: library.trackedFolders) { [weak self] in self?.request() }
    }

    func stop() {
        events?.stop()
        cancelDiscovery()
        cancel()
    }

    func cancel() {
        task?.cancel()
        task = nil
        pending = false
        force = false
        library?.checkingOriginals = false
    }

    // A burst of writes during a long audit needs just one follow-up pass.
    func request(verifyAll: Bool = false) {
        if !verifyAll { pendingDiscovery = true }
        pending = library?.photos.isEmpty == false
        force = force || verifyAll
        resume()
    }

    func requestDiscovery() {
        pendingDiscovery = true
        resumeDiscovery()
    }

    func cancelDiscovery() {
        folderTask?.cancel()
        folderTask = nil
        pendingDiscovery = false
        library?.scanningFolders = false
    }

    private func resumeDiscovery() {
        guard pendingDiscovery, folderTask == nil, let library, !library.trackedFolders.isEmpty,
              library.canUpdateOriginals else { return }
        pendingDiscovery = false
        library.scanningFolders = true
        folderTask = Task(priority: .utility) { [weak self, roots = library.trackedFolders, photos = library.photos, discovery] in
            defer {
                if !Task.isCancelled, let self {
                    folderTask = nil
                    self.library?.scanningFolders = false
                    resumeDiscovery()
                }
            }
            do {
                while !Task.isCancelled {
                    let changes = try await discovery.scan(roots: roots, photos: photos)
                    guard !Task.isCancelled, let self, let library = self.library else { return }
                    guard library.canUpdateOriginals else { pendingDiscovery = true; return }
                    library.newPhotos = changes.additions
                    library.possibleMoves = changes.possibleMoves
                    library.moveCandidates = changes.moveCandidates
                    library.offlineFolders = changes.offline
                    if !changes.settling { return }
                    // The final write may already have fired its only notification.
                    try await Task.sleep(for: .seconds(2))
                    guard library.canUpdateOriginals else { pendingDiscovery = true; return }
                    pendingDiscovery = false
                }
            } catch {
                if !Task.isCancelled { self?.library?.status = error.localizedDescription }
            }
        }
    }

    func resume() {
        resumeDiscovery()
        guard pending, task == nil, let library, library.canUpdateOriginals else { return }
        pending = false
        let verifyAll = force
        force = false
        library.checkingOriginals = true
        task = Task(priority: .utility) { [weak self, photos = library.photos, audit] in
            do {
                let issues = try await audit.scan(photos, verifyAll: verifyAll) { [weak self] early in
                    guard !Task.isCancelled, let library = self?.library, library.canUpdateOriginals else { return }
                    library.showOriginalIssues(library.originalIssues.merging(early) { _, new in new })
                }
                guard !Task.isCancelled, let self, let library = self.library else { return }
                if library.canUpdateOriginals {
                    library.showOriginalIssues(issues)
                    if verifyAll {
                        library.status = "Last check · " + (issues.isEmpty ? "All originals verified" : "\(issues.count) unavailable")
                    }
                } else {
                    pending = true
                }
                task = nil
                library.checkingOriginals = false
                resume()
            } catch {
                // The only throwing path is cancellation. cancel() cleared this task.
                assert(error is CancellationError)
            }
        }
    }
}
