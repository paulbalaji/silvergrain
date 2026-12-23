import CoreServices
import Foundation

@MainActor final class FolderEvents {
    private var stream: Stream?

    init?(folders: Set<URL>, trees: [URL] = [], changed: @escaping @MainActor @Sendable () -> Void) {
        let paths = Set(folders.filter(\.isFileURL).map { $0.standardizedFileURL.path })
        let roots = Set(trees.filter(\.isFileURL).map { $0.standardizedFileURL.path })
        guard !paths.isEmpty || !roots.isEmpty,
              let stream = Stream(paths: paths, roots: roots, changed: changed) else { return nil }
        self.stream = stream
    }

    func stop() {
        stream = nil
    }

    // Keep the non-Sendable CoreServices handle and its teardown together.
    // The stream borrows the callback until it is stopped and invalidated.
    private final class Stream {
        let ref: FSEventStreamRef
        let callback: Callback

        init?(paths: Set<String>, roots: Set<String>, changed: @escaping @MainActor @Sendable () -> Void) {
            callback = Callback(paths: paths, roots: roots, changed: changed)
            var context = FSEventStreamContext()
            context.info = Unmanaged.passUnretained(callback).toOpaque()
            let options = kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents
            guard let stream = FSEventStreamCreate(nil, { _, info, count, rawPaths, flags, _ in
                guard let info else { return }
                let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
                let paths = rawPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                for index in 0..<count where callback.matches(paths[index], flags[index]) {
                    MainActor.assumeIsolated { callback.changed() }
                    return
                }
            }, &context, Array(paths.union(roots)) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
               0.35, FSEventStreamCreateFlags(options)) else { return nil }
            FSEventStreamSetDispatchQueue(stream, .main)
            guard FSEventStreamStart(stream) else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                return nil
            }
            ref = stream
        }

        deinit {
            FSEventStreamStop(ref)
            FSEventStreamInvalidate(ref)
            FSEventStreamRelease(ref)
        }
    }

    private final class Callback: Sendable {
        let paths: Set<String>
        let roots: Set<String>
        let changed: @MainActor @Sendable () -> Void

        init(paths: Set<String>, roots: Set<String>, changed: @escaping @MainActor @Sendable () -> Void) {
            self.paths = paths
            self.roots = roots
            self.changed = changed
        }

        func matches(_ rawPath: UnsafePointer<CChar>, _ flags: FSEventStreamEventFlags) -> Bool {
            let rescan = kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMustScanSubDirs
            if flags & FSEventStreamEventFlags(rescan) != 0 { return true }
            let writes = kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified
                | kFSEventStreamEventFlagItemChangeOwner | kFSEventStreamEventFlagItemInodeMetaMod
            guard flags & FSEventStreamEventFlags(writes) != 0 else { return false }
            // FSEvents is recursive. Compare direct parents, standardizing the
            // directory rather than a possibly deleted file (/private/var vs /var).
            let parent = (String(cString: rawPath) as NSString).deletingLastPathComponent
            let directory = (parent as NSString).standardizingPath
            if paths.contains(parent) || paths.contains(directory) { return true }
            return roots.contains { directory == $0 || directory.hasPrefix($0 + "/") }
        }
    }
}
