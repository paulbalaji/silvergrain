import AppKit
import Grain

@MainActor enum JPEGmini {
    private static let identifier = "com.beamr.jpegmini"

    static var application: URL? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
              url.isFileURL, Bundle(url: url)?.bundleIdentifier == identifier else { return nil }
        return url
    }

    static func open(_ files: [RenderedJPEG]) async throws {
        try Task.checkCancellation()
        guard !files.isEmpty else { return }
        guard let application else { throw Failure("macOS could not find JPEGmini. The exports are still on disk.") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        let urls = try files.map { file in
            try Task.checkCancellation()
            return try file.verifiedURL()
        }
        // Launch Services confirms delivery to the app, not compression.
        try Task.checkCancellation()
        let receiver = try await NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: configuration)
        guard receiver.bundleIdentifier == identifier else {
            throw Failure("macOS did not confirm the handoff to JPEGmini.")
        }
    }
}
