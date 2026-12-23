import Foundation
import Grain

extension Library {
    var canUpdateOriginals: Bool { job == nil && !presenting && draft == nil }

    func startMonitoring() {
        stopMonitoring()
        guard !photos.isEmpty else { return }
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
    private var events: FolderEvents?
    private var task: Task<Void, Never>?
    private var pending = false
    private var force = false

    init(_ library: Library) {
        self.library = library
        audit = OriginalAudit(cache: library.catalogue.previews, project: library.catalogue.projectURL)
        watchFolders()
    }

    func watchFolders() {
        guard let library else { return }
        let folders = Set(library.photos.lazy.map { $0.url.deletingLastPathComponent() })
        events = FolderEvents(folders: folders) { [weak self] in self?.request() }
    }

    func stop() {
        events?.stop()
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
        pending = true
        force = force || verifyAll
        resume()
    }

    func resume() {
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
