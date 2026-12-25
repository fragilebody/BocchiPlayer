//
//  LibraryStore.swift
//  BocchiPlayer
//
//  What the Library remembers: the folders and files the user added, what they took off the list, the
//  anime they chose for files, and every video found with the episode it is. Files whose drive isn't
//  connected are known from here. Nothing in this file touches the videos themselves.
//

import Foundation

/// A video on disk, as last seen.
nonisolated struct LibraryRecord: Codable, Equatable, Sendable {
    /// The library folder it was found in; its own path when it was added by itself.
    var root: String
    var size: Int64
    /// When it came to be there.
    var added: Date
    var match: FileIdentifier.Match?
    /// Kept on disk by a torrent that hasn't finished it.
    var isUnfinished: Bool?
    /// When its anime was last looked for and not found.
    var triedAt: Date?
}

@MainActor
final class LibraryStore {
    private struct Stored: Codable {
        var folders: [String] = []
        var files: [String] = []
        var removed: Set<String> = []
        var choices: [String: Int] = [:]
        var records: [String: LibraryRecord] = [:]
        /// iOS opens what was picked elsewhere again only with these, by path.
        var bookmarks: [String: Data]?

        /// With every path written another way.
        func mapped(_ path: (String) -> String) -> Stored {
            func keys<Value>(_ values: [String: Value]) -> [String: Value] {
                Dictionary(values.map { (path($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
            }
            var out = self
            out.folders = folders.map(path)
            out.files = files.map(path)
            out.removed = Set(removed.map(path))
            out.choices = Dictionary(choices.map { key, choice in
                (key.hasPrefix(LibraryStore.pathChoice) ? LibraryStore.pathChoice + path(String(key.dropFirst(LibraryStore.pathChoice.count))) : key, choice)
            }, uniquingKeysWith: { a, _ in a })
            out.records = keys(records).mapValues { record in
                var record = record
                record.root = path(record.root)
                return record
            }
            out.bookmarks = bookmarks.map(keys)
            return out
        }
    }

    /// What a choice of "none of these" is kept as.
    static let noAnime = 0

    private static let pathChoice = "path:"

    private let file: URL?
    private let paths: StoredPaths
    private var state = Stored()
    /// Whether files and folders outside the app's own can only be opened with a bookmark (iOS).
    let needsBookmarks: Bool
    /// The files and folders opened with one, until the app ends.
    private var opened: [String: URL] = [:]
    /// Those that were deleted.
    private var gone: Set<String> = []
    /// Those being opened, and how many wait for that (`reopen`).
    private var resolving: Set<String> = [], waiters = 0
    /// Called when one was opened, or found to be deleted, after `reopen` had stopped waiting for it.
    var onLateAnswer: (() -> Void)?
    /// Tests have slow servers.
    var resolve: @Sendable (Data) -> Resolved = { LibraryStore.resolve($0) }

    /// Those that aren't open: their drive or server isn't there, or hasn't answered yet. What they hold isn't gone.
    var closed: Set<String> { Set((state.bookmarks ?? [:]).keys).subtracting(opened.keys).subtracting(gone) }

    /// - Parameter file: nil keeps it in memory only (tests).
    init(file: URL? = LibraryStore.defaultFile, paths: StoredPaths = .app, needsBookmarks: Bool? = nil) {
        self.file = file
        self.paths = paths
        self.needsBookmarks = needsBookmarks ?? (paths.home != nil)
        guard let file, let data = try? Data(contentsOf: file) else { return }
        do {
            state = try JSONDecoder().decode(Stored.self, from: data).mapped(paths.path)
        } catch {
            // Written over at the next change, so a copy is kept to look at.
            try? data.write(to: file.appendingPathExtension("unreadable"))
        }
    }

    nonisolated static var defaultFile: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
            .appendingPathComponent("library-files.json")
    }

    /// Folders the user added, in order.
    var folders: [String] { state.folders }
    /// Videos the user added by themselves.
    var files: [String] { state.files }
    /// Videos taken off the list that are still in a library folder.
    var removed: Set<String> { state.removed }
    var records: [String: LibraryRecord] { state.records }

    // MARK: - Adding and removing

    func add(folders: [String], files: [String]) {
        for folder in folders {
            if !state.folders.contains(folder) { state.folders.append(folder) }
            // Added again, it shows everything it holds.
            state.removed = state.removed.filter { !Self.isInside($0, folder) }
        }
        for file in files {
            if !state.files.contains(file) { state.files.append(file) }
            state.removed.remove(file)
        }
        save()
    }

    /// Takes a folder and what was found in it off the list.
    func removeFolder(_ folder: String) {
        state.folders.removeAll { $0 == folder }
        state.records = state.records.filter { $0.value.root != folder }
        state.removed = state.removed.filter { !Self.isInside($0, folder) }
        close([folder])
        save()
    }

    /// Takes videos off the list. The files stay where they are.
    func removeFiles(_ paths: Set<String>) {
        for path in paths {
            // It may be in a library folder too, or left by a torrent: the next scan would list it again.
            state.removed.insert(path)
            state.records[path] = nil
        }
        state.files.removeAll { paths.contains($0) }
        close(paths)
        save()
    }

    /// The files are gone. Unlike `removeFiles`, one that comes back is listed again.
    func forget(_ paths: Set<String>) {
        state.records = state.records.filter { !paths.contains($0.key) }
        save()
    }

    func setRecords(_ records: [String: LibraryRecord]) {
        guard records != state.records else { return }
        state.records = records
        save()
    }

    // MARK: - Choices

    /// The anime the user chose for files of this name (`noAnime`: none).
    func choice(path: String, name: FileName) -> Int? { state.choices[Self.choiceKey(path: path, name: name)] }

    func choose(_ mediaId: Int, path: String, name: FileName) {
        state.choices[Self.choiceKey(path: path, name: name)] = mediaId
        save()
    }

    /// Files of one show share a choice; one that names no show has its own.
    static func choiceKey(path: String, name: FileName) -> String { name.show?.key ?? pathChoice + path }

    // MARK: - Opening what was picked elsewhere

    /// Lets the app read `url`, now and after a relaunch.
    /// - Returns: The path it is known by. Nil when it can't be opened.
    func open(_ url: URL) -> String? {
        guard needsBookmarks else { return url.path }
        let path = paths.current(url.path)
        // The app's own folder is always open.
        if let home = paths.home, path == home || Self.isInside(path, home) { return path }
        if opened[path] != nil { return path }
        let isScoped = url.startAccessingSecurityScopedResource()
        guard let bookmark = try? url.bookmarkData() else {
            if isScoped { url.stopAccessingSecurityScopedResource() }
            return nil
        }
        state.bookmarks = (state.bookmarks ?? [:]).merging([path: bookmark]) { _, new in new }
        opened[path] = url
        gone.remove(path)
        return path
    }

    /// Opens what was picked at earlier launches, each by itself: a server that isn't there takes long to say so.
    /// A folder that was moved or renamed since is followed there.
    /// - Parameter limit: What hasn't answered by then goes on, and `onLateAnswer` tells.
    func reopen(waitingAtMost limit: Duration = .seconds(60)) async {
        let waiting = (state.bookmarks ?? [:]).filter { opened[$0.key] == nil && !resolving.contains($0.key) }
        guard !waiting.isEmpty else { return }
        waiters += 1
        defer { waiters -= 1 }
        let resolve = resolve
        for (path, bookmark) in waiting {
            resolving.insert(path)
            Task {
                // It blocks its thread meanwhile, and Swift's own are few.
                let found = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: resolve(bookmark)) }
                }
                resolving.remove(path)
                if take(found, for: path), waiters == 0 { onLateAnswer?() }
            }
        }
        let end = ContinuousClock.now + limit
        while !resolving.isDisjoint(with: waiting.keys), ContinuousClock.now < end {
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { return }
        }
    }

    /// - Returns: Whether it changes what there is to look through.
    private func take(_ found: Resolved, for path: String) -> Bool {
        let wasGone = gone.remove(path) != nil
        // Taken off the list, or picked again, while it was looked for.
        guard state.bookmarks?[path] != nil, opened[path] == nil else {
            if case .opened(let url, _) = found { url.stopAccessingSecurityScopedResource() }
            return false
        }
        switch found {
        case .closed:
            return wasGone
        case .gone:
            gone.insert(path)
            return !wasGone
        case .opened(let url, let bookmark):
            let now = paths.current(url.path)
            opened[now] = url
            if let bookmark { state.bookmarks?[path] = bookmark }
            if now != path {
                state = state.mapped { $0 == path ? now : Self.isInside($0, path) ? now + $0.dropFirst(path.count) : $0 }
            }
            if bookmark != nil || now != path { save() }
            return true
        }
    }

    enum Resolved: Sendable {
        /// With a new bookmark where the old one is out of date.
        case opened(URL, bookmark: Data?)
        /// It was deleted.
        case gone
        case closed
    }

    nonisolated static func resolve(_ bookmark: Data) -> Resolved {
        var isStale = false
        do {
            let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
            // Deleted in Files, it is in a Trash first, and the bookmark follows it there.
            if url.pathComponents.contains(".Trash") { return .gone }
            let isScoped = url.startAccessingSecurityScopedResource()
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                if isScoped { url.stopAccessingSecurityScopedResource() }
                return .closed
            }
            return .opened(url, bookmark: isStale ? try? url.bookmarkData() : nil)
        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
            return .gone
        } catch {
            return .closed
        }
    }

    func close(_ paths: some Sequence<String>) {
        for path in paths {
            opened.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
            gone.remove(path)
            state.bookmarks?[path] = nil
        }
        if state.bookmarks?.isEmpty == true { state.bookmarks = nil }
    }

    // MARK: - Internals

    nonisolated static func isInside(_ path: String, _ folder: String) -> Bool {
        path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state.mapped(paths.stored)).write(to: file, options: .atomic)
    }
}
