//
//  LibraryModel.swift
//  BocchiPlayer
//
//  The Library: every video on disk by anime, wherever it came from, and which file plays an episode.
//  Kept up to date by itself: folders are watched, and torrents say when they finish.
//

#if os(macOS)
import AppKit
#endif
import Combine
import Darwin
import Foundation
import Observation
import os
import KitaCore

/// A video in the Library.
nonisolated struct LibraryFile: Identifiable, Hashable, Sendable {
    var path: String
    var size: Int64
    var added: Date
    var quality: String?
    /// The anime and the episode, AniList's numbers. A film's is 1; an extra has none.
    var mediaId: Int?
    var episode: Int?
    /// In the app's download folder, so the app may delete it. The others are the user's own.
    var isDownload: Bool
    /// Its drive is there.
    var isConnected: Bool
    /// Kept on disk by a torrent that hasn't finished it (`LibraryModel.progress`).
    var isDownloading: Bool
    /// What a torrent left when it was removed before it had finished this.
    var isIncomplete = false

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var url: URL { URL(fileURLWithPath: path) }
}

/// An anime with files on disk.
struct LibraryAnime: Identifiable, Equatable {
    var id: Int
    /// Nil until AniList has said what it is.
    var media: ALMedia?
    /// By episode, extras last.
    var files: [LibraryFile]
    /// Episodes on disk that weren't watched.
    var unwatched: Int

    var size: Int64 { files.reduce(0) { $0 + $1.size } }
    var added: Date { files.map(\.added).max() ?? .distantPast }
    var isConnected: Bool { files.contains(where: \.isConnected) }
    var episodeCount: Int { Set(files.compactMap(\.episode)).count }
}

@MainActor
@Observable
final class LibraryModel {
    static let shared = LibraryModel()

    private(set) var anime: [LibraryAnime] = []
    /// Videos no anime was found for, by name.
    private(set) var unidentified: [LibraryFile] = []
    /// How much of the videos still downloading is there, by path.
    private(set) var progress: [String: Double] = [:]
    /// The folders have been looked through once.
    private(set) var hasScanned = false
    /// Shows whose anime is being looked for.
    private(set) var identifying = 0
    /// The folders the user added, for Library Folders….
    private(set) var folders: [Folder] = []

    struct Folder: Identifiable, Equatable {
        var path: String
        var isConnected: Bool
        var id: String { path }
    }

    /// What the Library asks of the rest of the app; tests answer for it.
    struct Surroundings {
        var downloadFolder: () -> URL
        /// The user's folder in the app's own, always looked through: BocchiPlayer's in Files, on iOS.
        var ownFolder: () -> String? = { nil }
        var torrents: () -> [TorrentManager.Video]
        /// Files removed torrents left, and what they were for.
        var leftFiles: () -> [String: TorrentLibrary.LeftFile]
        /// The titles of torrents picked for each anime.
        var pickedTitles: () -> [(title: String, mediaId: Int)]
        var lists: () -> [ALMedia]
        var media: (Int) -> ALMedia?
        /// Entries that `media` doesn't have, from AniList (or its last answer).
        var loadMedia: ([Int]) async -> [ALMedia]
        var history: () -> WatchHistory.Snapshot
        var identifier: FileIdentifier
        /// A torrent or stream was picked for the next play of the episode.
        var hasPick: (_ mediaId: Int, _ episode: Int) -> Bool
        /// Removes a torrent and leaves its files. False when it had to stay.
        var removeTorrent: (_ hash: String) -> Bool
        /// Files are about to go: the player lets go of them.
        var willTrash: (_ paths: Set<String>) -> Void
        var trash: (URL) throws -> Void
        /// They are gone. Those that couldn't be moved aren't among them: they are still to be kept.
        var didTrash: (_ paths: Set<String>) -> Void
        /// When the torrent was added that Play would go on downloading the episode from.
        var unfinishedTorrent: (_ mediaId: Int, _ episode: Int) -> Date?
    }

    @ObservationIgnored let store: LibraryStore
    @ObservationIgnored private let around: Surroundings
    @ObservationIgnored private var names: [String: FileName] = [:]
    @ObservationIgnored private var unreachable: Set<String> = []
    /// Library folders whose drive isn't there.
    @ObservationIgnored private var unreachableFolders: Set<String> = []
    /// Entries asked for because nothing else in the app had them.
    @ObservationIgnored private var loaded: [Int: ALMedia] = [:]
    /// Episode id → its files on disk, complete and in reach.
    private var playable: [String: [LibraryFile]] = [:]
    @ObservationIgnored var onPlayableChange: (() -> Void)?
    /// Asked for an episode that isn't on this device (`MacLibrary`).
    @ObservationIgnored var elsewhere: ((_ itemId: String) -> PlaybackSource?)?
    /// Copies from the Mac the folders weren't read for yet, with what they are there.
    @ObservationIgnored private var adopted: [String: FileIdentifier.Match] = [:]
    @ObservationIgnored private var asked: (episodeId: String, path: String)?
    /// Path → "hash:index", what the player knows a torrent's file by.
    @ObservationIgnored private var torrentIDs: [String: String] = [:]
    /// The files of torrents that aren't done.
    @ObservationIgnored private var downloadingTorrents: Set<String> = []

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var needsScan = false
    @ObservationIgnored private var identifyTask: Task<Void, Never>?
    /// Looks again some time after AniList or ani.zip couldn't be reached.
    @ObservationIgnored private var laterTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watched: [String] = []
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    @ObservationIgnored private var torrentState: [String] = []
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var loggedPrivately: Set<String> = []

    init(store: LibraryStore? = nil, surroundings: Surroundings? = nil) {
        self.store = store ?? LibraryStore(file: Self.dataFile)
        self.around = surroundings ?? .app
    }

    private static var dataFile: URL? {
        #if DEBUG
        if let folder = DebugLibrary.folder { return folder.appendingPathComponent("library-files.json") }
        // A second copy, without the torrents, doesn't know which files are finished: it keeps nothing.
        let environment = ProcessInfo.processInfo.environment
        if environment["BOCCHI_NO_TORRENTS"] != nil || environment["BOCCHI_SAMPLE_TORRENTS"] != nil { return nil }
        #endif
        return LibraryStore.defaultFile
    }

    // MARK: - Keeping up

    /// Once, after the torrents were restored: which files aren't finished is theirs to say.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        DownloadManager.shared.otherFiles = localFiles
        store.onLateAnswer = { [weak self] in self?.scanSoon() }
        noteTorrents(around.torrents())
        // What was there last time, until the folders were read.
        for (path, record) in store.records { names[path] = LibraryScanner.name(path: path, root: record.root) }
        rebuild()
        scanSoon()

        #if os(macOS)
        let mounts = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            mounts.publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in
                self?.watched = []
                self?.scanSoon()
            }.store(in: &subscriptions)
        }
        #else
        // iOS doesn't say when a folder changes: look again when the app is opened.
        NotificationCenter.default.publisher(for: AppEvent.didBecomeActive).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scanSoon() }.store(in: &subscriptions)
        #endif
        TorrentManager.shared.$rows.receive(on: RunLoop.main).sink { [weak self] in self?.torrentsChanged($0) }.store(in: &subscriptions)
        BocchiSettings.shared.$downloadFolderPath.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.scanSoon() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(0.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }.store(in: &subscriptions)
        AppState.shared.$watchStateRevision.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.rebuild() }.store(in: &subscriptions)
        // Back online: what couldn't be looked up may be now.
        ServerReachability.shared.$status.dropFirst().filter { $0 == .online }.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.identifySoon() }.store(in: &subscriptions)
    }

    /// Looks through the folders again, soon, however often it is called.
    func scanSoon() {
        needsScan = true
        guard isStarted, scanTask == nil else { return }
        scanTask = Task {
            while needsScan {
                try? await Task.sleep(for: .milliseconds(300))
                needsScan = false
                await scan()
            }
            scanTask = nil
        }
    }

    /// Torrents' progress moves every second; the folders are only read again when a file was finished.
    private func torrentsChanged(_ rows: [TorrentManager.Row]) {
        let videos = around.torrents()
        updateProgress(videos)
        let state = videos.map { "\($0.hash):\($0.index):\($0.progress >= 1):\($0.isKept):\($0.isChecking):\($0.isTorrentDone)" }
        guard state != torrentState else { return }
        torrentState = state
        scanSoon()
    }

    private func updateProgress(_ videos: [TorrentManager.Video]) {
        let fresh = Dictionary(videos.filter { $0.isKept && $0.progress < 1 && !$0.isChecking }
            .map { ($0.path, ($0.progress * 100).rounded(.down) / 100) }, uniquingKeysWith: max)
        if fresh != progress { progress = fresh }
    }

    func scan() async {
        await store.reopen(waitingAtMost: .seconds(1))
        let videos = around.torrents()
        let left = around.leftFiles()
        let downloads = around.downloadFolder().path
        let folders = [downloads] + [around.ownFolder()].compactMap(\.self)
        noteTorrents(videos)
        // A torrent says what is finished: its files are full size, or nearly, long before.
        var skipped = store.removed
        for video in videos where video.progress < 1 && !(video.isChecking && store.records[video.path] != nil) { skipped.insert(video.path) }
        let isTorrents = Set(videos.map(\.path))
        let incomplete = Set(left.filter { !$0.value.isComplete && !isTorrents.contains($0.key) }.keys)

        let finished = videos.filter { $0.progress >= 1 }.map(\.path) + left.keys.filter { !isTorrents.contains($0) }
        let request = LibraryScanner.Request(
            folders: folders + store.folders.filter { !folders.contains($0) },
            files: store.files + finished.filter { !LibraryStore.isInside($0, downloads) },
            skipped: skipped, known: store.records, namesKnown: Set(names.keys), closed: store.closed)
        let result = await LibraryScanner.scan(request)
        // Taken off the list while the folders were read: it stays off.
        let roots = Set(folders + store.folders + store.files + finished)
        var records = result.records.filter { !store.removed.contains($0.key) && roots.contains($0.value.root) }
        names.merge(result.names) { _, new in new }
        let checking = Set(videos.filter(\.isChecking).map(\.path))
        for path in records.keys where records[path]?.isUnfinished != nil && !checking.contains(path) { records[path]?.isUnfinished = nil }
        for video in videos where video.isKept && video.progress < 1 && records[video.path] == nil && !store.removed.contains(video.path) {
            records[video.path] = LibraryRecord(root: downloads, size: video.size, added: Self.wholeSeconds(video.added),
                                                match: store.records[video.path]?.match, isUnfinished: true)
            names[video.path] = names[video.path] ?? LibraryScanner.name(path: video.path, root: downloads)
        }
        for path in incomplete where records[path] != nil { records[path]?.isUnfinished = true }
        // Matched, chosen or tried while the folders were read: that is newer than what the scan started from.
        for (path, record) in store.records where records[path] != nil {
            records[path]?.match = record.match
            records[path]?.triedAt = record.triedAt
        }
        for (path, match) in adopted where records[path] != nil {
            records[path]?.match = match
            adopted[path] = nil
        }
        unreachable = result.unreachable
        unreachableFolders = result.unreachableRoots
        updateProgress(videos)
        store.setRecords(records)
        names = names.filter { records[$0.key] != nil }
        hasScanned = true
        rebuild()
        watch(request.folders)
        identifySoon()
    }

    private func noteTorrents(_ videos: [TorrentManager.Video]) {
        torrentIDs = Dictionary(videos.map { ($0.path, "\($0.hash):\($0.index)") }, uniquingKeysWith: { a, _ in a })
        downloadingTorrents = Set(videos.filter { !$0.isTorrentDone }.map(\.path))
    }

    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
    }

    private func watch(_ folders: [String]) {
        guard isStarted, folders != watched else { return }
        watcher?.stop()
        watched = folders
        watcher = FolderWatcher(folders: folders) { Task { @MainActor in LibraryModel.shared.scanSoon() } }
    }

    // MARK: - Which anime

    /// Looks for the anime of the files that have none, one show at a time.
    private func identifySoon() {
        guard isStarted, identifyTask == nil else { return }
        identifyTask = Task {
            await identify()
            identifyTask = nil
        }
    }

    /// Files looked up together: one show's, for one anime when that is known.
    private struct Lookup: Hashable {
        var show: FileName.Show?
        /// A file that names no show stands alone.
        var path: String?
        var mediaId: Int?
        /// What the user had chosen when it was put on the list.
        var choice: Int?
    }

    /// Asked again after a while, as nothing else may happen that asks.
    private func identifyLater() {
        guard isStarted, laterTask == nil else { return }
        laterTask = Task {
            try? await Task.sleep(for: BocchiConstants.Library.unreachableRetry)
            laterTask = nil
            identifySoon()
        }
    }

    func identify() async {
        defer { identifying = 0 }
        await loadMissingMedia()
        // Those ani.zip failed on, for a later round: it may be about that anime only.
        var skipped: Set<Lookup> = []
        var failures = 0
        // Again while files turn up; each has a match or was tried or skipped after one round.
        while true {
            let lookups = pendingLookups().filter { !skipped.contains($0.key) }
            guard !lookups.isEmpty else {
                if !skipped.isEmpty { identifyLater() }
                return
            }
            identifying = lookups.count
            let followed = FileIdentifier.FollowedTitles(around.lists())
            // The user's own shows first: they need no asking.
            for (lookup, paths) in lookups.sorted(by: { ($0.key.mediaId == nil ? 1 : 0, $0.value[0]) < ($1.key.mediaId == nil ? 1 : 0, $1.value[0]) }) {
                do {
                    try await identify(paths, lookup, followed: followed)
                    failures = 0
                } catch let error as AniZipClient.Unavailable where failures < 2 {
                    Log.network.notice("The Library left an anime for later: \(error.localizedDescription, privacy: .public)")
                    failures += 1
                    skipped.insert(lookup)
                } catch {
                    Log.network.notice("The Library couldn't look up an anime: \(error.localizedDescription, privacy: .public)")
                    // Offline, or AniList is down: tried again later. An entry it refuses is no reason to stop.
                    guard (error as? AniListError)?.isAboutOneEntry == true else {
                        identifyLater()
                        return
                    }
                    finish(paths, lookup, [:])
                }
                identifying -= 1
            }
        }
    }

    private func loadMissingMedia() async {
        let missing = anime.filter { $0.media == nil }.map(\.id)
        guard !missing.isEmpty else { return }
        for media in await around.loadMedia(missing) { loaded[media.id] = media }
        rebuild()
    }

    /// Those of `paths` still to be looked up this way: the user may have chosen their anime since.
    private func stillWanted(_ paths: [String], _ lookup: Lookup) -> [String] {
        paths.filter { path in
            guard let record = store.records[path], record.match == nil, let name = names[path] else { return false }
            return store.choice(path: path, name: name) == lookup.choice
        }
    }

    private func identify(_ paths: [String], _ lookup: Lookup, followed: FileIdentifier.FollowedTitles) async throws {
        let wanted = Set(stillWanted(paths, lookup).compactMap { names[$0] })
        guard !wanted.isEmpty else { return }
        let mediaId = lookup.mediaId
        var found = try await around.identifier.matches(wanted, mediaId: mediaId, isChosen: lookup.choice != nil, followed: followed)
        if let mediaId, found.count < wanted.count {
            // Not of that season after all.
            let others = Dictionary(grouping: wanted.filter { found[$0] == nil && $0.show != nil }, by: \.show)
            for names in others.values {
                found.merge(try await around.identifier.matches(Set(names), mediaId: nil, followed: followed)) { a, _ in a }
            }
            // A special that came with the show, and is no episode of it.
            for name in wanted where found[name] == nil && name.kind == .special { found[name] = .init(mediaId: mediaId) }
        }
        finish(paths, lookup, found)
    }

    /// The files may have changed meanwhile; what is still there takes its match.
    private func finish(_ paths: [String], _ lookup: Lookup, _ found: [FileName: FileIdentifier.Match]) {
        var records = store.records
        for path in stillWanted(paths, lookup) {
            guard let name = names[path] else { continue }
            records[path]?.match = found[name]
            records[path]?.triedAt = found[name] == nil ? Date() : nil
        }
        store.setRecords(records)
        rebuild()
    }

    private func pendingLookups() -> [Lookup: [String]] {
        let videos = Dictionary(around.torrents().map { ($0.path, $0.mediaId) }, uniquingKeysWith: { a, b in a ?? b })
        let left = around.leftFiles()
        // A torrent picked for an anime says what a file of the same show and number is.
        var picked: [FileName.Show: [Int?: Set<Int>]] = [:]
        for (title, mediaId) in around.pickedTitles() {
            let name = FileName(path: title)
            if let show = name.show, let episode = name.episode { picked[show, default: [:]][episode, default: []].insert(mediaId) }
        }
        var out: [Lookup: [String]] = [:]
        for (path, record) in store.records where record.match == nil {
            guard let name = names[path] else { continue }
            if let tried = record.triedAt, Date().timeIntervalSince(tried) < BocchiConstants.Library.retryInterval { continue }
            let choice = store.choice(path: path, name: name)
            if choice == LibraryStore.noAnime { continue }
            var mediaId = choice ?? videos[path].flatMap { $0 } ?? left[path]?.mediaId
            if mediaId == nil, let show = name.show, let episode = name.episode,
               let only = picked[show]?[episode], only.count == 1 { mediaId = only.first }
            // Nothing to go by.
            if mediaId == nil, name.show == nil { continue }
            out[Lookup(show: name.show, path: name.show == nil ? path : nil, mediaId: mediaId, choice: choice), default: []].append(path)
        }
        return out.mapValues { $0.sorted() }
    }

    /// Forgets that files weren't found, so the next look asks again (View ▸ Refresh).
    func retryUnidentified() {
        store.setRecords(store.records.mapValues { record in
            var record = record
            record.triedAt = nil
            return record
        })
        scanSoon()
    }

    /// The other files a choice for `file` goes for: those of the same show, seen as the same anime or as none.
    func filesSharingChoice(with file: LibraryFile) -> [String] {
        guard let name = names[file.path] else { return [file.path] }
        let key = LibraryStore.choiceKey(path: file.path, name: name)
        return store.records.keys.filter { path in names[path].map { LibraryStore.choiceKey(path: path, name: $0) == key } ?? false }.sorted()
    }

    /// The user says which anime a file is of (nil: none). It goes for every file of that show.
    func choose(_ mediaId: Int?, for file: LibraryFile) {
        guard let name = names[file.path] else { return }
        store.choose(mediaId ?? LibraryStore.noAnime, path: file.path, name: name)
        var records = store.records
        for path in filesSharingChoice(with: file) {
            records[path]?.match = nil
            records[path]?.triedAt = nil
        }
        store.setRecords(records)
        rebuild()
        identifySoon()
    }

    // MARK: - Adding and removing

    /// Adds videos and folders where they are.
    /// - Returns: False when there was nothing the Library can show.
    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        var folders: [String] = [], files: [String] = []
        for url in urls where url.isFileURL {
            var isFolder: ObjCBool = false
            guard let path = store.open(url) else { continue }
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            if exists, isFolder.boolValue {
                folders.append(path)
            } else if exists, LibraryScanner.isVideo(path) {
                files.append(path)
            } else {
                store.close([path])
            }
        }
        guard !folders.isEmpty || !files.isEmpty else { return false }
        store.add(folders: folders, files: files)
        rebuild()
        scanSoon()
        return true
    }

    /// A finished copy from the user's Mac: it is there what it was on the Mac, also where they corrected it.
    func adopt(_ path: String, _ match: FileIdentifier.Match, size: Int64) {
        adopted[path] = match
        names[path] = LibraryScanner.name(path: path, root: downloadFolder)
        var records = store.records
        records[path] = LibraryRecord(root: downloadFolder, size: size, added: Self.wholeSeconds(Date()), match: match)
        store.setRecords(records)
        rebuild()
        scanSoon()
    }

    var downloadFolder: String { around.downloadFolder().path }

    func removeFolder(_ path: String) {
        store.removeFolder(path)
        rebuild()
        scanSoon()
    }

    /// Takes the user's own files off the list; those in the download folder can only be deleted.
    func removeFromLibrary(_ files: [LibraryFile]) {
        store.removeFiles(Set(files.filter { !$0.isDownload }.map(\.path)))
        rebuild()
        scanSoon()
    }

    // MARK: - Deleting

    /// Which files are the app's downloads, to delete: those in its folder the user didn't add themselves.
    private func downloadTest() -> (String) -> Bool {
        let downloads = around.downloadFolder().path
        let ownFiles = Set(store.files), ownFolders = store.folders.filter { LibraryStore.isInside($0, downloads) }
        return { path in
            LibraryStore.isInside(path, downloads) && !ownFiles.contains(path) && !ownFolders.contains { LibraryStore.isInside(path, $0) }
        }
    }

    /// Those of `files` that can go to the Trash: only what is in the app's download folder, and not
    /// while its torrent is still downloading.
    func trashable(_ files: [LibraryFile]) -> [LibraryFile] {
        files.filter { $0.isDownload && $0.isConnected && !$0.isDownloading && !downloadingTorrents.contains($0.path) }
    }

    /// Those that were watched. One started again since is still wanted.
    func watched(_ files: [LibraryFile]) -> [LibraryFile] {
        let history = around.history()
        let progress = WatchProgress(lists: [:], history: history)
        return files.filter { file in
            guard let mediaId = file.mediaId, let episode = file.episode, let media = around.media(mediaId) ?? loaded[mediaId],
                  progress.hasWatched(media, episode: episode) else { return false }
            return history.entry(AnimeID.episode(mediaId, episode).string).map { $0.resumeSeconds < WatchHistory.viewingThreshold } ?? true
        }
    }

    /// Whether a torrent shares any of `files`, and goes with them.
    func hasTorrent(_ files: [LibraryFile]) -> Bool { files.contains { torrentIDs[$0.path] != nil } }

    /// Moves downloads to the Trash. A torrent that has one of them is removed first, and its other
    /// files stay: it would download the missing one again.
    /// - Returns: The files that couldn't be moved, and why the first couldn't.
    func moveToTrash(_ files: [LibraryFile]) -> (failed: [LibraryFile], error: Error?) {
        let folder = around.downloadFolder()
        let files = trashable(files)
        var safe = files.filter { Self.isReallyInside($0.url, folder) }
        var failed = files.filter { !safe.contains($0) }
        var firstError: Error? = failed.isEmpty ? nil : CocoaError(.fileWriteNoPermission)
        let hashes = Set(safe.compactMap { torrentIDs[$0.path]?.split(separator: ":").first.map(String.init) })
        // One that stays would download its files again.
        let staying = hashes.sorted().filter { !around.removeTorrent($0) }
        if !staying.isEmpty {
            let kept = safe.filter { file in staying.contains { torrentIDs[file.path]?.hasPrefix($0 + ":") == true } }
            failed += kept
            safe.removeAll { kept.contains($0) }
            firstError = firstError ?? CocoaError(.fileWriteUnknown)
        }
        around.willTrash(Set(safe.map(\.path)))
        var gone: Set<String> = []
        for file in safe {
            do {
                try around.trash(file.url)
                gone.insert(file.path)
            } catch CocoaError.fileNoSuchFile {
                gone.insert(file.path)
            } catch {
                failed.append(file)
                firstError = firstError ?? error
            }
        }
        Log.playback.notice("The Library moved \(gone.count) files to the Trash; \(failed.count) failed")
        around.didTrash(gone)
        for path in gone { torrentIDs[path] = nil }
        store.forget(gone)
        rebuild()
        scanSoon()
        return (failed, firstError)
    }

    /// Whether `file` is a plain file in `folder` once links and ".." are followed. Nothing else is deleted.
    nonisolated static func isReallyInside(_ file: URL, _ folder: URL) -> Bool {
        guard (try? FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType) == .typeRegular,
              let real = realPath(file), let base = realPath(folder), base != "/" else { return false }
        return LibraryStore.isInside(real, base)
    }

    nonisolated private static func realPath(_ url: URL) -> String? {
        guard let path = realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    // MARK: - The list

    func rebuild() {
        let isDownload = downloadTest()
        var byAnime: [Int: [LibraryFile]] = [:]
        var others: [LibraryFile] = []
        for (path, record) in store.records {
            let file = LibraryFile(path: path, size: record.size, added: record.added, quality: names[path]?.quality,
                                   mediaId: record.match?.mediaId, episode: record.match?.episode,
                                   isDownload: isDownload(path), isConnected: !unreachable.contains(path),
                                   isDownloading: record.isUnfinished == true && torrentIDs[path] != nil,
                                   isIncomplete: record.isUnfinished == true && torrentIDs[path] == nil)
            if let mediaId = file.mediaId { byAnime[mediaId, default: []].append(file) } else { others.append(file) }
        }
        let history = around.history()
        let fresh = byAnime.map { id, files in
            let media = around.media(id) ?? loaded[id]
            let watched = WatchProgress(lists: [:], history: history)
            let left = Set(files.compactMap(\.episode)).filter { episode in
                media.map { !watched.hasWatched($0, episode: episode) } ?? true
            }
            return LibraryAnime(id: id, media: media, files: files.sorted(by: Self.inOrder), unwatched: left.count)
        }.sorted { $0.id < $1.id }
        if fresh != anime || !Self.sameMedia(fresh, anime) { anime = fresh }
        let unknown = others.sorted { a, b in
            a.name == b.name ? a.path < b.path : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        if unknown != unidentified { unidentified = unknown }
        let added = store.folders.map { Folder(path: $0, isConnected: !unreachableFolders.contains($0)) }
        if added != folders { folders = added }

        var index: [String: [LibraryFile]] = [:]
        for file in byAnime.values.joined() where file.isConnected && !file.isDownloading && !file.isIncomplete {
            if let id = file.mediaId, let episode = file.episode { index[AnimeID.episode(id, episode).string, default: []].append(file) }
        }
        if index != playable {
            playable = index
            onPlayableChange?()
            // Pages show what plays offline.
            if isStarted { DownloadManager.shared.otherFiles = localFiles }
        }
    }

    /// Two entries count as equal when only their details differ (`ALMedia.==`).
    private static func sameMedia(_ a: [LibraryAnime], _ b: [LibraryAnime]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.media?.title == $1.media?.title && $0.media?.coverImage == $1.media?.coverImage }
    }

    nonisolated static func inOrder(_ a: LibraryFile, _ b: LibraryFile) -> Bool {
        if a.episode != b.episode { return (a.episode ?? .max) < (b.episode ?? .max) }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    // MARK: - Playing

    /// For KitaCore, which plays what is on disk before asking the server.
    private var localFiles: DownloadManager.OtherFiles {
        DownloadManager.OtherFiles(source: { [weak self] in self?.source(for: $0, isOffline: $1) },
                                   contains: { [weak self] in LocalFileID($0) != nil || self?.files(for: $0).isEmpty == false })
    }

    /// Every episode there is, for the user's other devices (`FileSharer`).
    var playableFiles: [LibraryFile] { playable.values.flatMap { $0 }.sorted { $0.path < $1.path } }

    /// The files of an episode (`al:<id>:<n>`, or a film's `al:<id>`), newest first.
    func files(for itemId: String) -> [LibraryFile] {
        guard let id = AnimeID(itemId) else { return [] }
        return (playable[AnimeID.episode(id.mediaId, id.episode ?? 1).string] ?? []).sorted { $0.added > $1.added }
    }

    /// How many episodes of an anime play without the network.
    func episodesOnDisk(of mediaId: Int) -> Int {
        // By the list: `playable` has every anime's.
        guard let files = anime.first(where: { $0.id == mediaId })?.files else { return 0 }
        return Set(files.filter { $0.isConnected && !$0.isDownloading && !$0.isIncomplete }.compactMap(\.episode)).count
    }

    /// The next play of its episode uses this file, also when there is another one or a torrent was picked.
    func playNext(_ file: LibraryFile) {
        guard let mediaId = file.mediaId, let episode = file.episode else { return }
        asked = (AnimeID.episode(mediaId, episode).string, file.path)
    }

    /// The file that plays an item. Nil when a torrent or stream was just picked for it, or a newer
    /// torrent is still downloading it; offline, the file is all there is.
    func source(for itemId: String, isOffline: Bool) -> PlaybackSource? {
        if let file = LocalFileID(itemId) { return file.source }
        guard let id = AnimeID(itemId), !TorrentService.forcesStreaming else { return nil }
        let episode = id.episode ?? 1
        let files = files(for: itemId)
        guard let newest = files.first else {
            return !isOffline && around.hasPick(id.mediaId, episode) ? nil : elsewhere?(itemId)
        }
        if let asked, asked.episodeId == AnimeID.episode(id.mediaId, episode).string {
            self.asked = nil
            if let file = files.first(where: { $0.path == asked.path }), FileManager.default.fileExists(atPath: file.path) { return source(of: file) }
        }
        if !isOffline {
            if around.hasPick(id.mediaId, episode) { return nil }
            if let torrent = around.unfinishedTorrent(id.mediaId, episode), torrent > newest.added { return nil }
        }
        guard let file = files.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            // Deleted a moment ago, or its drive was pulled.
            scanSoon()
            return nil
        }
        Log.playback.notice("Episode \(episode) of \(id.mediaId) from the Library")
        return source(of: file)
    }

    /// The player logs what it plays; the name of a video that may be private stays out of bug reports.
    func keepOutOfLogs(_ path: String) {
        guard names[path]?.isRelease != true, loggedPrivately.insert(path).inserted else { return }
        LogScrubber.register(path)
        LogScrubber.register((path as NSString).lastPathComponent)
    }

    private func source(of file: LibraryFile) -> PlaybackSource {
        keepOutOfLogs(file.path)
        return PlaybackSource(url: file.url, method: .directPlay, sourceId: torrentIDs[file.path] ?? LocalFileID(path: file.path).id)
    }
}

extension LibraryModel.Surroundings {
    static var app: Self {
        Self(downloadFolder: {
                #if DEBUG
                if let folder = DebugLibrary.downloads { return folder }
                #endif
                return BocchiSettings.downloadFolder
             },
             ownFolder: {
                #if os(iOS)
                URL.documentsDirectory.path
                #else
                nil
                #endif
             },
             torrents: { TorrentManager.shared.videos },
             leftFiles: { TorrentLibrary.shared.leftFiles },
             pickedTitles: { SourceResolver.shared.pickedTitles },
             lists: { (AnimeCatalog.shared.cachedLists() ?? [:]).values.flatMap { $0 } },
             media: { AnimeCatalog.shared.cached($0) },
             loadMedia: { ids in
                var out: [ALMedia] = []
                let ids = ids.sorted()
                for start in stride(from: 0, to: ids.count, by: 50) {
                    let search = ALSearch(sort: ["ID"], ids: Array(ids[start..<min(start + 50, ids.count)]))
                    out += (try? await AnimeCatalog.shared.search(search).media) ?? AnimeCatalog.shared.cachedSearch(search) ?? []
                }
                return out
             },
             history: { WatchHistory.shared.snapshot },
             identifier: .live(.shared),
             hasPick: { SourceResolver.shared.hasPick(mediaId: $0, episode: $1) || StreamResolver.shared.hasPick(mediaId: $0, episode: $1) },
             removeTorrent: { TorrentManager.shared.remove($0, deleteFiles: false) },
             willTrash: { paths in
                if let url = PlaybackManager.shared.currentSource?.url, paths.contains(url.path) { PlaybackManager.shared.stopPlayback() }
             },
             trash: {
                #if os(macOS)
                try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
                #else
                // iOS has no Trash.
                try FileManager.default.removeItem(at: $0)
                #endif
             },
             didTrash: { TorrentLibrary.shared.forgetLeftFiles($0) },
             unfinishedTorrent: { mediaId, episode in
                guard let media = AnimeCatalog.shared.cached(mediaId) else { return nil }
                let zip = AnimeCatalog.shared.aniZip.kept(anilistId: mediaId)
                return SourceResolver.shared.unfinishedTorrent(for: media, episode: episode, zip: zip).map {
                    TorrentLibrary.shared.entries[$0]?.added ?? .distantPast
                }
             })
    }
}

#if DEBUG
/// `BOCCHI_LIBRARY=<folder>`: the Library keeps its data in that folder instead of the user's, and has its
/// "Downloads" for the download folder (or `BOCCHI_LIBRARY_DOWNLOADS=<folder>`). The watch history and
/// the torrents are kept there too, so playing from it leaves the user's alone.
nonisolated enum DebugLibrary {
    static let downloads = ProcessInfo.processInfo.environment["BOCCHI_LIBRARY_DOWNLOADS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? folder?.appendingPathComponent("Downloads")
    static let folder = ProcessInfo.processInfo.environment["BOCCHI_LIBRARY"].map { URL(fileURLWithPath: $0, isDirectory: true) }
}
#endif
