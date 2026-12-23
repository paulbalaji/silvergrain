import CoreServices
import Foundation

@MainActor final class FolderEvents {
    private var stream: Stream?

    init?(folders: Set<URL>, changed: @escaping @MainActor @Sendable () -> Void) {
        let paths = Set(folders.filter(\.isFileURL).map { $0.standardizedFileURL.path })
        guard !paths.isEmpty, let stream = Stream(paths: paths, changed: changed) else { return nil }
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

        init?(paths: Set<String>, changed: @escaping @MainActor @Sendable () -> Void) {
            callback = Callback(paths: paths, changed: changed)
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
            }, &context, Array(paths) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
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
        let changed: @MainActor @Sendable () -> Void

        init(paths: Set<String>, changed: @escaping @MainActor @Sendable () -> Void) {
            self.paths = paths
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
            return paths.contains(parent) || paths.contains((parent as NSString).standardizingPath)
        }
    }
}
