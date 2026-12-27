//
//  TorrentManager.swift
//  BocchiPlayer
//
//  The torrents' lives across launches, as Shiru's torrent client keeps them: each one's resume
//  data is saved (now and then, and at quit) so it comes back at the next launch; torrents not kept
//  on disk are cleared at launch unless Settings say to keep files; finished torrents seed up to
//  the seeding limit, dropping the best-shared first.
//

import Foundation
import Combine
import os
import KitaCore
import TorrentKit

@MainActor
final class TorrentManager: ObservableObject {
    static let shared = TorrentManager()

    nonisolated struct Row: Identifiable, Equatable, Sendable {
        var hash: String
        var name: String
        var status: TorrentStatus
        var mediaId: Int?
        var keep: Bool
        var savePath: URL
        /// What holds it back, if anything.
        var waitsFor: Wait?
        /// It goes on by itself, unlike one the user paused.
        var isWaiting: Bool { waitsFor != nil }
        /// Only the episode played on mobile data is selected, so being finished says nothing about the rest.
        var isNarrowed = false
        var id: String { hash }

        enum Wait: Sendable {
            case wifi, connection
            /// It is copied from there (`MacCopies`).
            case mac

            var label: String {
                switch self {
                case .wifi: "Waiting for Wi-Fi"
                case .connection: "No connection"
                case .mac: "Waiting for your Mac"
                }
            }
        }
    }

    /// There is no network at all (iOS says so).
    var isOffline = false {
        didSet { if isOffline != oldValue { tick() } }
    }

    @Published private(set) var rows: [Row] = []

    private let service: TorrentService
    private let library: TorrentLibrary
    private var refresh: Timer?
    private var events: Task<Void, Never>?
    private var lastResumeSave = Date.distantPast
    private var waitingResume: [String: CheckedContinuation<Void, Never>] = [:]
    /// Finished torrents the user resumed: the sharing limits leave them running until a limit changes.
    private var resumedByUser: Set<String> = []
    /// The videos of torrents that have everything (`videos`).
    private var doneVideos: [String: (entry: TorrentLibrary.Entry?, folder: URL, videos: [Video])] = [:]
    /// The app's own download folder, whose leftovers are deleted at launch.
    private let ownFolder: URL
    /// The app's folder has another path after an update (iOS), so the torrents' files are always in today's.
    private let movesWithApp: Bool
    /// The torrent playing as a stream: a status line now and then, and when its data stops.
    private var stallWatch = TorrentStallWatch()
    private var lastStreamStatus = Date.distantPast
    static let streamStatusInterval: TimeInterval = 30

    init(service: TorrentService = .shared, library: TorrentLibrary = .shared,
         ownFolder: URL = BocchiConstants.Torrent.defaultDownloadFolder, movesWithApp: Bool = StoredPaths.app.home != nil) {
        self.service = service
        self.library = library
        self.ownFolder = ownFolder
        self.movesWithApp = movesWithApp
    }

    /// At launch: bring back the torrents of the last session and start watching them.
    func start() {
        guard events == nil else { return }
        #if DEBUG
        // Torrents and Library start the session too when they are opened.
        let environment = ProcessInfo.processInfo.environment
        if environment["BOCCHI_SAMPLE_TORRENTS"] != nil { rows = SampleTorrents.rows }
        if environment["BOCCHI_NO_TORRENTS"] != nil || environment["BOCCHI_SAMPLE_TORRENTS"] != nil { return }
        #endif
        restore(keepFiles: BocchiSettings.shared.keepFiles)
        events = Task { [weak self] in
            guard let stream = self?.service.engine.events() else { return }
            for await event in stream { self?.handle(event) }
        }
        refresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in TorrentManager.shared.tick() }
        }
    }

    func restore(keepFiles: Bool) {
        for entry in library.entries.values {
            guard let url = library.resumeDataURL(entry.hash), let data = try? Data(contentsOf: url) else {
                library.forget(entry.hash)
                continue
            }
            do {
                // Where the files were saved, not today's folder: Settings may have moved new downloads elsewhere.
                let savePath = (movesWithApp ? nil : Self.savePath(inResumeData: data)) ?? service.downloadFolder
                let handle = try service.engine.add(.resumeData(data), savePath: savePath)
                // Its resume data may be from while another torrent streamed.
                Self.hold(handle, false)
                if !entry.keep && !keepFiles {
                    // Streamed last time and not to be kept: its files go now.
                    removeStreamed(handle)
                    library.forget(entry.hash)
                    continue
                }
                // Adding a torrent starts it.
                if entry.isPaused == true { handle.pause() }
                // Quit on mobile data (`narrow`).
                if entry.isNarrowed == true {
                    Self.wantAll(of: handle)
                    library.setNarrowed(false, entry.hash)
                }
            } catch {
                Log.playback.error("Could not restore torrent \(entry.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
                library.forget(entry.hash)
            }
        }
        sweepOrphans()
        tick()
    }

    /// Removes a torrent with its files, but for those an earlier torrent left to be kept: the same
    /// batch may have been added again for another of its episodes. All stay when what was kept is unknown.
    private func removeStreamed(_ handle: TorrentHandle) {
        let files = handle.files.map { (path: handle.url(of: $0).path, size: $0.size) }
        let mediaId = library.entries[handle.infoHash]?.mediaId
        var left: [String: TorrentLibrary.LeftFile] = [:]
        for file in files where library.hasLostTrack || library.leftFiles[file.path] != nil {
            // Noted anew: it may have been finished since, or deleted and only half streamed again.
            guard let onDisk = Self.bytesOnDisk(URL(fileURLWithPath: file.path)) else { continue }
            left[file.path] = .init(mediaId: library.leftFiles[file.path]?.mediaId ?? mediaId, isComplete: onDisk >= file.size)
        }
        let deletesAll = left.isEmpty && !library.hasLostTrack
        _ = library.leave(left)
        service.engine.remove(handle, deleteFiles: deletesAll)
        guard !deletesAll else { return }
        for (path, _) in files where left[path] == nil && FileManager.default.fileExists(atPath: path) {
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                Log.playback.error("Could not delete a streamed file: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The folder libtorrent's resume data says the torrent's files are in.
    nonisolated static func savePath(inResumeData data: Data) -> URL? {
        guard let path = Bencode.decode(data)?["save_path"]?.string, path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Deletes what the download folder holds that no torrent accounts for: files left behind by a
    /// torrent that was forgotten without its files (its resume data was missing, or the app quit
    /// before saving it). Only the default folder, which is the app's own; a folder chosen in
    /// Settings may hold the user's other files. Skipped while any torrent doesn't know its files
    /// yet, since what it owns can't be told, and once what was kept can't be told either.
    private func sweepOrphans() {
        guard !library.hasLostTrack else {
            Log.playback.error("Untracked downloads are left alone: what was kept couldn't be read")
            return
        }
        let folder = service.downloadFolder.standardizedFileURL
        guard folder == ownFolder.standardizedFileURL else { return }
        let torrents = service.torrents
        guard torrents.allSatisfy(\.hasMetadata) else { return }
        let claimed = Self.claimedNames(torrents.map { ($0.infoHash, $0.files.map(\.path)) })
            .union(Self.names(ofFiles: library.leftFiles.keys, in: folder))
        for url in Self.orphans(in: folder, claimed: claimed) {
            do {
                try FileManager.default.removeItem(at: url)
                Log.playback.notice("Deleted an untracked download: \(url.lastPathComponent, privacy: .public)")
            } catch {
                Log.playback.error("Could not delete \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The top-level names in the download folder that belong to torrents: each file's first path
    /// component (a single file, or the torrent's own folder), and libtorrent's part file
    /// (`.<infohash>.parts`, pieces of files that weren't selected).
    nonisolated static func claimedNames(_ torrents: [(infoHash: String, paths: [String])]) -> Set<String> {
        var names: Set<String> = []
        for torrent in torrents {
            names.insert(".\(torrent.infoHash).parts")
            for path in torrent.paths {
                if let first = path.split(separator: "/", omittingEmptySubsequences: true).first { names.insert(String(first)) }
            }
        }
        return names
    }

    /// The top-level names in `folder` that the files at `paths` are in.
    nonisolated static func names(ofFiles paths: some Sequence<String>, in folder: URL) -> Set<String> {
        let base = folder.standardizedFileURL.path + "/"
        return Set(paths.compactMap { path in
            let path = URL(fileURLWithPath: path).standardizedFileURL.path
            return path.hasPrefix(base) ? path.dropFirst(base.count).split(separator: "/").first.map(String.init) : nil
        })
    }

    /// The items directly in `folder` whose names aren't claimed. `.DS_Store` is left alone.
    nonisolated static func orphans(in folder: URL, claimed: Set<String>) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { !claimed.contains($0.lastPathComponent) && $0.lastPathComponent != ".DS_Store" }
    }

    private func handle(_ event: TorrentEvent) {
        switch event {
        case .added(let hash):
            Log.playback.notice("Torrent \(hash, privacy: .public) added: \(self.displayName(hash), privacy: .public)")
        case .removed(let hash):
            Log.playback.notice("Torrent \(hash, privacy: .public) removed")
        case .resumeData(let hash, let data):
            if library.entries[hash] != nil, let url = library.resumeDataURL(hash) {
                try? data.write(to: url, options: .atomic)
            }
            waitingResume.removeValue(forKey: hash)?.resume()
        case .metadataReceived(let hash):
            let handle = service.engine.torrent(infoHash: hash)
            Log.playback.notice("Torrent \(hash, privacy: .public) metadata: \(self.displayName(hash), privacy: .public), \(handle?.files.count ?? 0) files")
            handle?.requestResumeData()
            follow()
        case .finished(let hash):
            // "Has all it wants", said of one that wants nothing yet: prepared, or chosen a moment ago.
            guard hash != service.preparedHash, service.engine.torrent(infoHash: hash)?.selectsNothing != true else { return }
            Log.playback.notice("Torrent \(hash, privacy: .public) finished: \(self.displayName(hash), privacy: .public)")
            service.engine.torrent(infoHash: hash)?.requestResumeData()
            enforceSeedingLimit()
            if library.entries[hash]?.keep == true, hash != narrowedHash, let title = library.entries[hash]?.title {
                AppNotifications.shared.downloadFinished(title)
            }
        case .error(let hash, let message):
            Log.playback.error("Torrent \(hash ?? "-", privacy: .public): \(message, privacy: .public)")
            // Others may be downloading beside it.
            if let hash, hash == playingStream?.hash {
                PlayerEventLog.shared.add(.error, "The torrent reported an error.", detail: message)
            }
        }
    }

    private func tick() {
        let now = ContinuousClock.now, wasAsleep = now - lastTick > .seconds(5), wasSuspended = isSuspended
        lastTick = now
        follow()
        // iOS suspended the app with the session running, and closed its sockets.
        if rule != nil, wasAsleep, !wasSuspended, !isSuspended { service.engine.resume() }
        let fresh = service.torrents.map { handle in
            let entry = library.entries[handle.infoHash], isNarrowed = handle.infoHash == narrowedHash
            let status = handle.status
            return Row(hash: handle.infoHash, name: status.name.isEmpty ? entry?.title ?? handle.infoHash : status.name,
                       status: status, mediaId: entry?.mediaId, keep: entry?.keep ?? false, savePath: handle.savePath,
                       waitsFor: status.progress < 1 || isNarrowed ? wait(of: handle.infoHash, status) : nil,
                       isNarrowed: isNarrowed)
        }.sorted { ($0.status.state == .seeding ? 1 : 0, $0.name) < ($1.status.state == .seeding ? 1 : 0, $1.name) }
        if fresh != rows { rows = fresh }
        enforceSeedingLimit()
        // Streaming from a paused torrent starts it for good. Playing its finished file doesn't.
        if let hash = playingStream?.hash { library.setPaused(false, hash) }
        let isStreaming = announceFinishedStream()
        holdOthers(than: isStreaming ? playingStream?.hash : nil)
        let playback = PlaybackManager.shared
        TorrentPreparer.shared.check(current: playback.currentItem?.id, isPlaying: playback.currentSource != nil)
        NextEpisodeFinder.shared.check(isComplete: playback.currentSource != nil && !isStreaming)
        logStream(fresh)
        if Date().timeIntervalSince(lastResumeSave) > 300 {
            lastResumeSave = Date()
            for handle in service.torrents where handle.hasMetadata { handle.requestResumeData() }
            rememberSession()
        }
    }

    private func wait(of hash: String, _ status: TorrentStatus) -> Row.Wait? {
        let isHeld = waiting.contains(hash)
        if isOffline { return isHeld || !status.isPaused ? .connection : nil }
        guard isHeld else { return nil }
        return switch rule?.network {
        case .mobile: .wifi
        case .unknown: .connection
        case .unlimited, nil: nil
        }
    }

    @discardableResult
    private func rememberSession() -> Task<Void, Never> {
        let service = service
        return Task.detached(priority: .utility) { service.remember() }
    }

    /// The torrent whose file is playing, streamed or from disk.
    private var playingHash: String? {
        guard let hash = PlaybackManager.shared.currentSource?.sourceId?.split(separator: ":").first.map(String.init),
              library.entries[hash] != nil else { return nil }
        return hash
    }

    struct Stream: Equatable {
        /// "<hash>:<index>"
        var sourceId: String
        var hash: String
        var index: Int
    }

    /// The torrent and file index playing as a stream now.
    private var playingStream: Stream? { Self.playingStream }

    private static var playingStream: Stream? {
        guard let source = PlaybackManager.shared.currentSource, source.input != nil,
              let sourceId = source.sourceId else { return nil }
        let parts = sourceId.split(separator: ":")
        guard parts.count == 2, let index = Int(parts[1]) else { return nil }
        return Stream(sourceId: sourceId, hash: String(parts[0]), index: index)
    }

    private func displayName(_ hash: String) -> String {
        let name = service.engine.torrent(infoHash: hash)?.status.name ?? ""
        return name.isEmpty ? library.entries[hash]?.title ?? "(no name yet)" : name
    }

    /// For bug reports: the streaming torrent's state every `streamStatusInterval`, and a line when
    /// its data stops for a while (and when it comes back).
    private func logStream(_ rows: [Row]) {
        let row = playingStream.flatMap { stream in rows.first { $0.hash == stream.hash } }
        let status = row?.status
        let done = status.map { $0.state == .finished || $0.state == .seeding || $0.isPaused
            || ($0.totalWanted > 0 && $0.totalWantedDone >= $0.totalWanted) } ?? true
        let now = Date()
        switch stallWatch.update(hash: row?.hash, rate: status?.downloadRate ?? 0, done: done, now: now) {
        case .stalled?:
            PlayerEventLog.shared.add(.warning, "The torrent has sent no data for \(Int(TorrentStallWatch.threshold)) s.", detail: status.map(Self.describe))
            if let row { Log.playback.error("Torrent \(row.hash, privacy: .public) stalled: no data for \(Int(TorrentStallWatch.threshold)) s, \(Self.describe(row.status), privacy: .public)") }
        case .resumed?:
            PlayerEventLog.shared.add(.info, "The torrent sends data again.", detail: status.map(Self.describe))
            if let row { Log.playback.notice("Torrent \(row.hash, privacy: .public) data again: \(Self.describe(row.status), privacy: .public)") }
        case nil:
            break
        }
        guard let row, now.timeIntervalSince(lastStreamStatus) >= Self.streamStatusInterval else { return }
        lastStreamStatus = now
        Log.playback.notice("Torrent \(row.hash, privacy: .public) streaming: \(Self.describe(row.status), privacy: .public)")
    }

    nonisolated static func describe(_ status: TorrentStatus) -> String {
        let rate = ByteCountFormatter.string(fromByteCount: Int64(status.downloadRate), countStyle: .binary)
        let wanted = status.totalWanted > 0 ? Double(status.totalWantedDone) / Double(status.totalWanted) : status.progress
        let swarm = status.swarmSeeds.map { seeds in "swarm \(seeds) seeds/\(status.swarmPeers ?? 0) peers" } ?? "swarm unknown"
        return "\(status.state) \(String(format: "%.1f", wanted * 100))% of selected, \(rate)/s, "
            + "\(status.peers) peers (\(status.seeds) seeds), \(swarm)"
            + (status.isPaused ? ", paused" : "") + (status.errorMessage.map { ", error: \($0)" } ?? "")
    }

    /// The episode playing from a torrent stream has all its pieces now: the player's seek-bar
    /// previews can read the file on disk instead of only what it has buffered.
    /// - Returns: Whether a stream plays that is still being downloaded.
    private func announceFinishedStream() -> Bool {
        guard let stream = playingStream, let handle = service.engine.torrent(infoHash: stream.hash),
              let file = handle.files.first(where: { $0.index == stream.index }) else { return false }
        guard file.progress >= 1 else { return true }
        PlaybackManager.shared.previewFileReady(handle.url(of: file), sourceId: stream.sourceId)
        return false
    }

    // MARK: - Other downloads while one streams

    /// The torrents held back for the one that streams.
    private(set) var held: Set<String> = []
    /// What each of them may still take: they go on, but leave the line and the connections to the stream.
    nonisolated static let heldRate = 1 << 20, heldConnections = 30

    /// Holds back every other torrent that downloads, until `streaming` is nil: the episode is all there, or
    /// playback ended.
    func holdOthers(than streaming: String?) {
        var hold: Set<String> = []
        if let streaming {
            for handle in service.torrents where handle.infoHash != streaming {
                let status = handle.status
                if !status.isPaused, status.state == .downloading || status.state == .downloadingMetadata { hold.insert(handle.infoHash) }
            }
        }
        guard hold != held else { return }
        for handle in service.torrents where hold.contains(handle.infoHash) != held.contains(handle.infoHash) {
            Self.hold(handle, hold.contains(handle.infoHash))
        }
        if held.isEmpty { Log.playback.notice("Holding back \(hold.count) other downloads while an episode streams") }
        held = hold
    }

    private static func hold(_ handle: TorrentHandle, _ on: Bool) {
        handle.setDownloadLimit(on ? heldRate : 0)
        handle.setMaxConnections(on ? heldConnections : 0)
    }

    // MARK: - When torrents may run (iOS)

    /// Nil: always.
    var rule: TorrentRule? {
        didSet { if rule != oldValue { tick() } }
    }
    /// Paused by the rule. They go on by themselves once it lets them.
    private(set) var waiting: Set<String> = []
    private(set) var isSuspended = false
    /// The stream whose torrent's other files wait for Wi-Fi.
    private var narrowed: Stream?
    private var narrowedHash: String? { narrowed?.hash }
    private var lastTick = ContinuousClock.now

    /// What the user watches, for `follow`.
    struct Watching {
        var stream: Stream?
        /// A video was chosen, and what it plays from isn't there yet.
        var isOpening = false
        var isPlaying = false

        static func now() -> Watching {
            let playback = PlaybackManager.shared
            return Watching(stream: playingStream, isOpening: playback.currentItem != nil && playback.currentSource == nil,
                            isPlaying: [.playing, .loading].contains(AetherPlayer.shared.playbackState))
        }
    }
    /// Something has played since the app was left (picture in picture), so iOS keeps it running for the next video too.
    private var playsWithAppLeft = false
    /// Tests watch without a player.
    var watching: () -> Watching = Watching.now

    /// The torrent the user waits for: the episode playing isn't all there, or its file list is on the way.
    private(set) var isNeededNow = false

    /// Pauses and resumes the torrents, and the whole session, as `rule` says.
    func follow() {
        guard let rule else { return }
        let watching = watching(), stream = watching.stream
        let wanted = stream?.hash ?? (watching.isOpening ? service.openedHash : nil)
        // With the app left, only a video that plays keeps iOS from suspending it, and the one that follows by itself:
        // not one that is paused, or was being opened when the user left.
        if rule.isAppOpen { playsWithAppLeft = false } else if watching.isPlaying, !watching.isOpening { playsWithAppLeft = true }
        let isWatched = rule.isAppOpen || watching.isPlaying || watching.isOpening && playsWithAppLeft
        var uses: [TorrentRule.Use] = [], still: Set<String> = []
        // The next episode's torrent is among those of the service only once it is chosen.
        if service.preparedHash != nil, isWatched { uses.append(.streaming) }
        isNeededNow = false
        for handle in service.torrents {
            let hash = handle.infoHash, status = handle.status, entry = library.entries[hash]
            // Once the episode is all there, its torrent is like any other: it can be read while paused.
            let needsMore = hash == wanted && !(hash == stream?.hash && handle.files.contains { $0.index == stream?.index && $0.progress >= 1 })
            let use: TorrentRule.Use = if needsMore, isWatched { .streaming }
                else if !handle.hasMetadata { .fileList }
                else if Self.isDone(status) || status.progress >= 1 { .sharing }
                else { entry?.keep == true ? .keeping : .rest }
            if use == .streaming { isNeededNow = true }
            if !status.isPaused || waiting.contains(hash) { uses.append(use) }
            if rule.allows(use) {
                if waiting.contains(hash), entry?.isPaused != true { handle.resume() }
            } else if !status.isPaused {
                handle.pause()
                still.insert(hash)
            } else if waiting.contains(hash) {
                still.insert(hash)
            }
        }
        waiting = still
        if rule.network == .unlimited {
            narrow(to: nil)
        } else if stream != nil || !watching.isOpening {
            // While another video is being opened, it stays as it is.
            narrow(to: stream)
        }

        guard isSuspended == rule.runs(for: uses) else { return }
        isSuspended.toggle()
        if isSuspended { service.engine.suspend() } else { service.engine.resume() }
        Log.playback.notice("Torrents \(self.isSuspended ? "stopped" : "go on", privacy: .public): app \(rule.isAppOpen ? "open" : "left", privacy: .public), \(String(describing: rule.network), privacy: .public) network\(rule.hasTask ? ", with a task" : "", privacy: .public)")
    }

    /// On mobile data only the episode is downloaded, not the rest of its torrent.
    private func narrow(to stream: Stream?) {
        guard narrowed != stream else { return }
        if let old = narrowedHash, old != stream?.hash {
            if wantsAll(old), let handle = service.engine.torrent(infoHash: old) { Self.wantAll(of: handle) }
            library.setNarrowed(false, old)
        }
        narrowed = nil
        guard let stream, wantsAll(stream.hash), let handle = service.engine.torrent(infoHash: stream.hash) else { return }
        handle.selectOnly(fileIndex: stream.index)
        narrowed = stream
        library.setNarrowed(true, stream.hash)
    }

    private func wantsAll(_ hash: String) -> Bool { library.isKept(hash) || BocchiSettings.streamedDownload }

    private static func wantAll(of handle: TorrentHandle) {
        let count = (handle.files.map(\.index).max() ?? -1) + 1
        handle.setPriorities(Array(repeating: .normal, count: count))
    }

    /// A torrent's videos by name (none until its file list is known).
    func videoFiles(of hash: String) -> [TorrentFile] {
        #if DEBUG
        if let files = SampleTorrents.files(of: hash) { return files }
        #endif
        guard let handle = service.engine.torrent(infoHash: hash) else { return [] }
        return TorrentService.videoFiles(in: handle.files)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: - Actions

    func pause(_ hash: String) {
        resumedByUser.remove(hash)
        waiting.remove(hash)
        library.setPaused(true, hash)
        service.engine.torrent(infoHash: hash)?.pause()
        tick()
    }

    func resume(_ hash: String) {
        library.setPaused(false, hash)
        if let handle = service.engine.torrent(infoHash: hash) {
            // Noted before it runs, or a sharing limit could pause it again at once.
            if handle.status.progress >= 1 { resumedByUser.insert(hash) }
            handle.resume()
        }
        if library.isKept(hash) { startedKeeping?() }
        tick()
    }

    /// - Parameter deleteFiles: Its files too, for good. Otherwise they stay, and the Library has them.
    /// - Returns: False when it had to stay.
    @discardableResult
    func remove(_ hash: String, deleteFiles: Bool) -> Bool {
        let handle = service.engine.torrent(infoHash: hash)
        if let handle, !deleteFiles, !library.leave(filesToLeave(handle)) {
            AppState.shared.errorMessage = "The torrent couldn't be removed: which files to keep couldn't be saved. Is the disk full?"
            return false
        }
        if playingHash == hash { PlaybackManager.shared.stopPlayback() }
        resumedByUser.remove(hash)
        doneVideos[hash] = nil
        waiting.remove(hash)
        if let handle {
            if deleteFiles { library.forgetLeftFiles(handle.files.map { handle.url(of: $0).path }) }
            service.engine.remove(handle, deleteFiles: deleteFiles)
        }
        library.forget(hash)
        tick()
        return true
    }

    /// What the torrent has on disk, to be kept without it.
    private func filesToLeave(_ handle: TorrentHandle) -> [String: TorrentLibrary.LeftFile] {
        let mediaId = library.entries[handle.infoHash]?.mediaId
        let isChecking = Self.isChecking(handle.status)
        var out: [String: TorrentLibrary.LeftFile] = [:]
        for file in handle.files {
            let url = handle.url(of: file)
            if isChecking, file.progress < 1 {
                // Its progress says nothing yet; what is on disk does.
                guard let onDisk = Self.bytesOnDisk(url) else { continue }
                out[url.path] = .init(mediaId: mediaId, isComplete: onDisk >= file.size)
            } else if file.progress > 0 {
                out[url.path] = .init(mediaId: mediaId, isComplete: file.progress >= 1)
            }
        }
        return out
    }

    nonisolated static func isChecking(_ status: TorrentStatus) -> Bool {
        status.isUnchecked
    }

    /// What a file takes on disk: a download not finished is as long as the whole, with holes. Nil without the file.
    nonisolated static func bytesOnDisk(_ url: URL) -> Int64? {
        // A URL of its own: they remember what they were told before, also for the ones made from them.
        guard let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .fileAllocatedSizeKey]), let size = values.fileSize else { return nil }
        return Int64(min(size, values.fileAllocatedSize ?? size))
    }

    /// Keep on disk: download every file and keep it after quitting.
    func setKeep(_ keep: Bool, _ hash: String) {
        let handle = service.engine.torrent(infoHash: hash)
        if keep, let handle, library.entries[hash] == nil {
            // From a magnet link. Without this the next launch would take its files for leftovers.
            library.note(handle: handle, mediaId: nil, title: displayName(hash), keep: true)
        }
        library.setKeep(keep, hash)
        if keep, let handle {
            let files = handle.files
            if !files.isEmpty { handle.requestResumeData() }
            Self.wantAll(of: handle)
            // On mobile data `follow` narrows it again.
            if narrowedHash == hash { narrowed = nil }
            // One that has everything stays paused if it was: it would only start sharing.
            if files.isEmpty || files.contains(where: { $0.progress < 1 }) {
                library.setPaused(false, hash)
                handle.resume()
                startedKeeping?()
            }
        }
        tick()
    }

    /// Called when the user has a torrent kept on disk that isn't all there: iOS then lets it go on with the app left.
    var startedKeeping: (() -> Void)?

    /// A torrent's video, for the Library.
    struct Video: Equatable, Sendable {
        var path: String
        var hash: String
        var index: Int
        var size: Int64
        var progress: Double
        var mediaId: Int?
        var isKept: Bool
        /// Its progress isn't known yet: the files are being checked.
        var isChecking: Bool
        /// The torrent has everything it is to download.
        var isTorrentDone: Bool
        var added: Date
    }

    /// The videos of every torrent that knows its files.
    var videos: [Video] {
        #if DEBUG
        if ProcessInfo.processInfo.environment["BOCCHI_SAMPLE_TORRENTS"] != nil { return SampleTorrents.videos }
        #endif
        return service.torrents.filter(\.hasMetadata).flatMap { handle in
            let entry = library.entries[handle.infoHash]
            let status = handle.status
            // Asked every second while anything downloads: one that has everything is only read once.
            let isDone = status.state == .seeding, folder = handle.savePath
            if isDone, let done = doneVideos[handle.infoHash], done.entry == entry, done.folder == folder { return done.videos }
            let videos = TorrentService.videoFiles(in: handle.files).map { file in
                Video(path: handle.url(of: file).path, hash: handle.infoHash, index: file.index, size: file.size, progress: file.progress,
                      mediaId: entry?.mediaId, isKept: entry?.keep ?? false,
                      isChecking: Self.isChecking(status), isTorrentDone: status.progress >= 1, added: entry?.added ?? .distantPast)
            }
            doneVideos[handle.infoHash] = isDone && videos.allSatisfy { $0.progress >= 1 } ? (entry, folder, videos) : nil
            return videos
        }
    }

    /// What the torrent has on disk: its folder or file. Empty while nothing is there.
    func itemsOnDisk(of hash: String) -> [URL] {
        guard let handle = service.engine.torrent(infoHash: hash) else { return [] }
        return Self.topItems(of: handle.files.map(\.path), in: handle.savePath)
    }

    nonisolated static func topItems(of paths: [String], in folder: URL) -> [URL] {
        var seen = Set<String>()
        return paths.compactMap { $0.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init) }
            .filter { seen.insert($0).inserted }
            .map { folder.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Whether the torrent knows its files, so there may be some to delete.
    func knowsFiles(_ hash: String) -> Bool {
        #if DEBUG
        if let files = SampleTorrents.files(of: hash) { return !files.isEmpty }
        #endif
        return service.engine.torrent(infoHash: hash)?.hasMetadata ?? false
    }

    /// Called when the user changes a sharing limit in Settings.
    func seedingLimitsChanged() {
        resumedByUser.removeAll()
        enforceSeedingLimit()
    }

    /// Finished torrents that have hit the share-ratio limit, or sit beyond the max seeding count
    /// (highest ratio first), are paused. What is currently playing never stops.
    func enforceSeedingLimit() {
        let countLimit = max(BocchiSettings.shared.seedingLimit, 0)
        let ratioLimit = max(BocchiSettings.shared.seedingRatioLimit, 0)
        let playing = PlaybackManager.shared.currentSource?.sourceId?.split(separator: ":").first.map(String.init)
        let handles = service.torrents
        let candidates = handles.compactMap { handle -> (hash: String, ratio: Double)? in
            let s = handle.status
            guard Self.isDone(s), !s.isPaused else { return nil }
            return (handle.infoHash, s.ratio)
        }
        let toPause = Self.torrentsToPause(seeding: candidates, maxCount: countLimit, maxRatio: ratioLimit,
                                           playing: playing, resumed: resumedByUser)
        guard !toPause.isEmpty else { return }
        for handle in handles where toPause.contains(handle.infoHash) {
            handle.pause()
            if handle.hasMetadata { handle.requestResumeData() }
        }
    }

    /// Has everything it was to download. One that nothing is selected of yet says "finished" too, and pausing
    /// it would disconnect the peers it was just given.
    nonisolated static func isDone(_ status: TorrentStatus) -> Bool {
        status.state == .seeding || (status.state == .finished && status.totalWanted > 0)
    }

    /// Pure selection of active finished/seeding torrent hashes to pause:
    /// 1. Any torrent with `ratio >= maxRatio` (when `maxRatio > 0`).
    /// 2. Any remaining torrents beyond `maxCount`, highest ratio first.
    /// Neither takes the one playing or the ones the user resumed, though those count towards `maxCount`.
    nonisolated static func torrentsToPause(
        seeding: [(hash: String, ratio: Double)],
        maxCount: Int,
        maxRatio: Double,
        playing: String? = nil,
        resumed: Set<String> = []
    ) -> Set<String> {
        let eligible = seeding.filter { $0.hash != playing }
        var pause: Set<String> = []
        if maxRatio > 0 {
            for item in eligible where item.ratio >= maxRatio && !resumed.contains(item.hash) {
                pause.insert(item.hash)
            }
        }
        let remaining = eligible.filter { !pause.contains($0.hash) }
        let limit = max(maxCount, 0)
        if remaining.count > limit {
            for item in remaining.filter({ !resumed.contains($0.hash) }).sorted(by: { ($0.ratio, $0.hash) > ($1.ratio, $1.hash) }).prefix(remaining.count - limit) {
                pause.insert(item.hash)
            }
        }
        return pause
    }

    /// At quit: every torrent's resume data written, waiting at most `timeout`.
    func saveAll(timeout: Duration = .seconds(2)) async {
        let session = rememberSession()
        await saveResumeData(timeout: timeout)
        await session.value
    }

    private func saveResumeData(timeout: Duration) async {
        let handles = service.torrents.filter { $0.hasMetadata && library.entries[$0.infoHash] != nil }
        guard !handles.isEmpty else { return }
        // Not a task group (see `SourceSearch`): each torrent's wait, and a timer that
        // ends them all, as plain tasks.
        let waits = handles.map { handle in
            Task { @MainActor in
                await withCheckedContinuation { continuation in
                    self.waitingResume[handle.infoHash] = continuation
                    handle.requestResumeData()
                }
            }
        }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            for continuation in self.waitingResume.values { continuation.resume() }
            self.waitingResume.removeAll()
        }
        for wait in waits { await wait.value }
        timer.cancel()
    }
}

/// Notices when the streaming torrent's data stops arriving for `threshold` seconds, and when it
/// comes back (each once). Done or paused torrents, and another torrent starting, reset it.
nonisolated struct TorrentStallWatch: Sendable {
    static let threshold: TimeInterval = 20
    enum Change: Equatable { case stalled, resumed }

    private var hash: String?
    private var idleSince: Date?
    private(set) var isStalled = false

    mutating func update(hash: String?, rate: Int, done: Bool, now: Date) -> Change? {
        if hash != self.hash {
            self.hash = hash
            idleSince = nil
            isStalled = false
        }
        guard hash != nil, !done else {
            idleSince = nil
            isStalled = false
            return nil
        }
        if rate > 0 {
            idleSince = nil
            guard isStalled else { return nil }
            isStalled = false
            return .resumed
        }
        let since = idleSince ?? now
        idleSince = since
        guard !isStalled, now.timeIntervalSince(since) >= Self.threshold else { return nil }
        isStalled = true
        return .stalled
    }
}
