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

    struct Row: Identifiable, Equatable {
        var hash: String
        var name: String
        var status: TorrentStatus
        var mediaId: Int?
        var keep: Bool
        var savePath: URL
        var id: String { hash }
    }

    @Published private(set) var rows: [Row] = []

    private let service: TorrentService
    private let library: TorrentLibrary
    private var refresh: Timer?
    private var events: Task<Void, Never>?
    private var lastResumeSave = Date.distantPast
    private var waitingResume: [String: CheckedContinuation<Void, Never>] = [:]

    init(service: TorrentService = .shared, library: TorrentLibrary = .shared) {
        self.service = service
        self.library = library
    }

    /// At launch: bring back the torrents of the last session and start watching them.
    func start() {
        guard events == nil else { return }
        restore()
        events = Task { [weak self] in
            guard let stream = self?.service.engine.events() else { return }
            for await event in stream { self?.handle(event) }
        }
        refresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in TorrentManager.shared.tick() }
        }
    }

    private func restore() {
        let keepFiles = BocchiSettings.shared.keepFiles
        for entry in library.entries.values {
            guard let url = library.resumeDataURL(entry.hash), let data = try? Data(contentsOf: url) else {
                library.forget(entry.hash)
                continue
            }
            do {
                // Where the files were saved, not today's folder: Settings may have moved new downloads elsewhere.
                let savePath = Self.savePath(inResumeData: data) ?? service.downloadFolder
                let handle = try service.engine.add(.resumeData(data), savePath: savePath)
                if !entry.keep && !keepFiles {
                    // Streamed last time and not to be kept: its files go now.
                    service.engine.remove(handle, deleteFiles: true)
                    library.forget(entry.hash)
                }
            } catch {
                Log.playback.error("Could not restore torrent \(entry.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
                library.forget(entry.hash)
            }
        }
        sweepOrphans()
        tick()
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
    /// yet, since what it owns can't be told.
    private func sweepOrphans() {
        let folder = service.downloadFolder.standardizedFileURL
        guard folder == BocchiConstants.Torrent.defaultDownloadFolder.standardizedFileURL else { return }
        let torrents = service.engine.torrents
        guard torrents.allSatisfy(\.hasMetadata) else { return }
        let claimed = Self.claimedNames(torrents.map { ($0.infoHash, $0.files.map(\.path)) })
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

    /// The items directly in `folder` whose names aren't claimed. `.DS_Store` is left alone.
    nonisolated static func orphans(in folder: URL, claimed: Set<String>) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { !claimed.contains($0.lastPathComponent) && $0.lastPathComponent != ".DS_Store" }
    }

    private func handle(_ event: TorrentEvent) {
        switch event {
        case .resumeData(let hash, let data):
            if library.entries[hash] != nil, let url = library.resumeDataURL(hash) {
                try? data.write(to: url, options: .atomic)
            }
            waitingResume.removeValue(forKey: hash)?.resume()
        case .metadataReceived(let hash):
            service.engine.torrent(infoHash: hash)?.requestResumeData()
        case .finished(let hash):
            service.engine.torrent(infoHash: hash)?.requestResumeData()
            enforceSeedingLimit()
            if library.entries[hash]?.keep == true, let title = library.entries[hash]?.title {
                AppNotifications.shared.downloadFinished(title)
            }
        case .error(let hash, let message):
            Log.playback.error("Torrent \(hash ?? "-", privacy: .public): \(message, privacy: .public)")
        default:
            break
        }
    }

    private func tick() {
        let fresh = service.engine.torrents.map { handle in
            let entry = library.entries[handle.infoHash]
            let status = handle.status
            return Row(hash: handle.infoHash, name: status.name.isEmpty ? entry?.title ?? handle.infoHash : status.name,
                       status: status, mediaId: entry?.mediaId, keep: entry?.keep ?? false, savePath: handle.savePath)
        }.sorted { ($0.status.state == .seeding ? 1 : 0, $0.name) < ($1.status.state == .seeding ? 1 : 0, $1.name) }
        if fresh != rows { rows = fresh }
        announceFinishedStream()
        if Date().timeIntervalSince(lastResumeSave) > 300 {
            lastResumeSave = Date()
            for handle in service.engine.torrents where handle.hasMetadata { handle.requestResumeData() }
        }
    }

    /// The episode playing from a torrent stream has all its pieces now: the player's seek-bar
    /// previews can read the file on disk instead of only what it has buffered.
    private func announceFinishedStream() {
        let playback = PlaybackManager.shared
        guard let source = playback.currentSource, source.input != nil, let sourceId = source.sourceId else { return }
        let parts = sourceId.split(separator: ":")
        guard parts.count == 2, let index = Int(parts[1]),
              let handle = service.engine.torrent(infoHash: String(parts[0])),
              let file = handle.files.first(where: { $0.index == index }), file.progress >= 1 else { return }
        playback.previewFileReady(handle.url(of: file), sourceId: sourceId)
    }

    // MARK: - Actions

    func pause(_ hash: String) { service.engine.torrent(infoHash: hash)?.pause(); tick() }
    func resume(_ hash: String) { service.engine.torrent(infoHash: hash)?.resume(); tick() }

    func remove(_ hash: String, deleteFiles: Bool) {
        if let handle = service.engine.torrent(infoHash: hash) { service.engine.remove(handle, deleteFiles: deleteFiles) }
        library.forget(hash)
        tick()
    }

    /// Keep on disk: download every file and keep it after quitting.
    func setKeep(_ keep: Bool, _ hash: String) {
        library.setKeep(keep, hash)
        if keep, let handle = service.engine.torrent(infoHash: hash) {
            let count = (handle.files.map(\.index).max() ?? -1) + 1
            handle.setPriorities(Array(repeating: .normal, count: max(count, 0)))
            handle.resume()
        }
        tick()
    }

    /// Finished torrents beyond the seeding limit stop, the one that has shared the most first.
    /// What is playing never stops.
    func enforceSeedingLimit() {
        let limit = max(BocchiSettings.shared.seedingLimit, 0)
        let playing = PlaybackManager.shared.currentSource?.sourceId?.split(separator: ":").first.map(String.init)
        let seeding = service.engine.torrents.filter {
            let s = $0.status
            return (s.state == .seeding || s.state == .finished) && !s.isPaused && $0.infoHash != playing
        }
        guard seeding.count > limit else { return }
        for handle in seeding.sorted(by: { $0.status.ratio > $1.status.ratio }).prefix(seeding.count - limit) {
            handle.pause()
        }
    }

    /// At quit: every torrent's resume data written, waiting at most `timeout`.
    func saveAll(timeout: Duration = .seconds(2)) async {
        let handles = service.engine.torrents.filter { $0.hasMetadata && library.entries[$0.infoHash] != nil }
        guard !handles.isEmpty else { return }
        // Not a task group (see `SourceResolver.search`): each torrent's wait, and a timer that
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
