//
//  LibraryScanner.swift
//  BocchiPlayer
//
//  Finds the videos in the library's folders, and hears when something in them changes.
//

import CoreServices
import Foundation

nonisolated enum LibraryScanner {
    struct Request: Sendable {
        /// Walked, with everything in them.
        var folders: [String]
        /// Looked at by themselves.
        var files: [String]
        /// Not to be listed: taken off the list, or not finished downloading.
        var skipped: Set<String>
        /// What earlier scans found, to notice what is gone and what is only out of reach.
        var known: [String: LibraryRecord]
        var namesKnown: Set<String>
        /// Folders and files that couldn't be opened (`LibraryStore.closed`).
        var closed: Set<String> = []
    }

    struct Result: Sendable {
        var records: [String: LibraryRecord]
        /// How each video not in `namesKnown` reads.
        var names: [String: FileName]
        /// Those on a drive that isn't connected.
        var unreachable: Set<String>
        /// The folders and files asked for that are on one.
        var unreachableRoots: Set<String>
    }

    @concurrent static func scan(_ request: Request) async -> Result {
        var records: [String: LibraryRecord] = [:]
        var unreachable: Set<String> = []

        func note(_ url: URL, _ path: String, root: String) {
            guard records[path] == nil, !request.skipped.contains(path), isVideo(path),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return }
            var record = request.known[path] ?? LibraryRecord(root: root, size: 0, added: added(values))
            record.root = root
            record.size = Int64(values.fileSize ?? 0)
            records[path] = record
        }

        var unreachableRoots = Set((request.folders + request.files).filter { request.closed.contains($0) || !isReachable($0) })
        for folder in request.folders where !unreachableRoots.contains(folder) {
            // Paths as the folder's is written, also when it is reached through a link: torrents' files
            // and the user's removals are told by their path.
            let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: folder, isDirectory: true), includingPropertiesForKeys: Array(keys),
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs])
            while let url = walk?.nextObject() as? URL { note(url, folder + "/" + url.relativePath, root: folder) }
        }
        for file in request.files where !unreachableRoots.contains(file) { note(URL(fileURLWithPath: file), file, root: file) }

        // Pulled while it was being read: what wasn't found there isn't gone.
        unreachableRoots.formUnion((request.folders + request.files).filter { !isReachable($0) })
        let roots = Set(request.folders).union(request.files)
        for (path, record) in request.known where records[path] == nil && roots.contains(record.root) && !request.skipped.contains(path) {
            // Gone, unless the drive is.
            guard unreachableRoots.contains(record.root) else { continue }
            records[path] = record
            unreachable.insert(path)
        }

        var names: [String: FileName] = [:]
        for (path, record) in records where !request.namesKnown.contains(path) { names[path] = name(path: path, root: record.root) }
        return Result(records: records, names: names, unreachable: unreachable, unreachableRoots: unreachableRoots)
    }

    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey]

    private static func added(_ values: URLResourceValues) -> Date {
        // Whole seconds, as kept on disk.
        let date = values.addedToDirectoryDate ?? values.creationDate ?? Date()
        return Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
    }

    static func isVideo(_ path: String) -> Bool {
        BocchiConstants.Torrent.videoExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// The folder's own name counts: it may be the show's.
    static func name(path: String, root: String) -> FileName {
        guard root != path, LibraryStore.isInside(path, root) else {
            // Added by itself. The folder it is in may name the show, those above it are the user's.
            return FileName(path: path.split(separator: "/").suffix(2).joined(separator: "/"))
        }
        return FileName(path: (root as NSString).lastPathComponent + "/" + path.dropFirst(root.count).drop { $0 == "/" })
    }

    /// Whether what `path` holds can be told: its drive is there, and macOS lets the app read it. The
    /// file or folder itself may be gone.
    static func isReachable(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        if parts.count >= 2, parts[0] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])") { return false }
        return !FileManager.default.fileExists(atPath: path) || FileManager.default.isReadableFile(atPath: path)
    }
}

#if os(macOS)
/// Says when something in some folders changes.
nonisolated final class FolderWatcher: @unchecked Sendable {
    /// What a call needs, kept alive by the stream itself.
    private final class Handler {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "FolderWatcher", qos: .utility)

    /// - Parameter onChange: Called on a queue of its own, at most every few seconds: a download
    ///   changes its folder all the time.
    init?(folders: [String], onChange: @escaping @Sendable () -> Void) {
        guard !folders.isEmpty else { return nil }
        let handler = Handler(onChange)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(), retain: { info in
            info.map { UnsafeRawPointer(Unmanaged<Handler>.fromOpaque($0).retain().toOpaque()) }
        }, release: { info in
            if let info { Unmanaged<Handler>.fromOpaque(info).release() }
        }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().onChange()
        }, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    func stop() {
        guard let stream else { return }
        // After a call that is under way.
        queue.sync {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        self.stream = nil
    }

    deinit { stop() }
}
#else
/// iOS has nothing like it: the Library looks again when the app is opened.
nonisolated final class FolderWatcher: Sendable {
    init?(folders: [String], onChange: @escaping @Sendable () -> Void) { return nil }
    func stop() {}
}
#endif
