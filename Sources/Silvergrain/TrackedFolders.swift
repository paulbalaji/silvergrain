import Foundation
import Grain

extension Library {
    func trackFolder(_ url: URL) {
        guard canUpdateOriginals, url.isFileURL else { return }
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        let info = try? root.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey])
        guard info?.isDirectory == true, info?.volumeIsLocal == true, root.path != "/",
              root.path != URL.homeDirectory.resolvingSymlinksInPath().path else {
            error = "Choose a local photo folder inside this location."
            return
        }
        if trackedFolders.contains(where: { $0.path == root.path }) { scanFolders(); return }
        setTrackedFolders(trackedFolders + [root])
    }

    func stopTracking(_ root: URL) {
        guard canUpdateOriginals else { return }
        setTrackedFolders(trackedFolders.filter { $0 != root })
    }

    private func setTrackedFolders(_ roots: [URL]) {
        do {
            try catalogue.saveTrackedFolders(roots)
            trackedFolders = roots
            startMonitoring()
        } catch { self.error = error.localizedDescription }
    }

    func scanFolders() { monitor?.requestDiscovery() }
    func stopFolderScan() { monitor?.cancelDiscovery() }

    func reviewNewPhotos() {
        guard canUpdateOriginals, !scanningFolders, !newPhotos.isEmpty else { return }
        reviewAdditions = newPhotos
        sheet = .ingest
    }

    func locateFolder(_ root: URL) {
        guard canUpdateOriginals, !scanningFolders, trackedFolders.contains(root) else { return }
        locatingFolder = root
        sheet = .findOriginals
    }

    func relocateFolder(_ review: FolderRelocation, selected: [FolderMatch]) {
        run { [self] in
            status = "Verifying folder…"
            let result = try await catalogue.relocateFolder(review, selected: selected)
            trackedFolders = result.folders
            applyRelinks(result.families)
            status = "Tracking \(review.destination.lastPathComponent) · Reconnected \(result.families.count)"
        }
    }

    func reviewMoves() {
        guard canUpdateOriginals, !scanningFolders, !possibleMoves.isEmpty else { return }
        reviewingMoves = true
        sheet = .findOriginals
    }
}
