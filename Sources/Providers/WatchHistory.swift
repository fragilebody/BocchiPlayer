//
//  WatchHistory.swift
//  BocchiPlayer
//
//  Where each episode was left off, kept on this Mac: AniList counts episodes watched but has no
//  resume points. A guest's watched episodes live here too.
//

import Foundation
import os

nonisolated final class WatchHistory: @unchecked Sendable {
    static let shared = WatchHistory()

    struct Entry: Codable, Equatable, Sendable {
        var positionSeconds: Double
        var durationSeconds: Double
        var isPlayed: Bool
        var updatedAt: Date

        /// Where to go on from: 0 once watched, unless it was started over since. An episode counts
        /// as watched a little before its end, so a stop in the credits isn't a new start.
        var resumeSeconds: Double {
            guard isPlayed else { return positionSeconds }
            return positionSeconds < durationSeconds * 0.8 ? positionSeconds : 0
        }
    }

    /// A copy to read without locking.
    struct Snapshot: Sendable {
        var entries: [String: Entry]
        func entry(_ id: String) -> Entry? { entries[id] }
    }

    private let url: URL?
    private let state: OSAllocatedUnfairLock<[String: Entry]>
    /// Changes not yet on disk, and when the file was last written (`save(within:)`).
    private let disk = OSAllocatedUnfairLock(initialState: (unsaved: false, written: Date.distantPast))
    /// Writes one at a time, in order.
    private let writer = DispatchQueue(label: "WatchHistory.writer", qos: .utility)

    /// - Parameter url: nil keeps it in memory only (tests).
    init(url: URL? = WatchHistory.defaultURL) {
        self.url = url
        var loaded: [String: Entry] = [:]
        if let url, let data = try? Data(contentsOf: url) {
            loaded = (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
        }
        state = OSAllocatedUnfairLock(initialState: loaded)
    }

    static var defaultURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("watch-history.json")
    }

    var snapshot: Snapshot { Snapshot(entries: state.withLock { $0 }) }

    func entry(_ id: String) -> Entry? { state.withLock { $0[id] } }

    /// Remembers where `id` stopped. Near the end counts as watched, and starts over next time.
    /// - Parameter saveWithin: How old the file may get before this change goes to disk. Playback
    ///   records every few seconds; writing the file each time would touch the disk every few
    ///   seconds for as long as an episode is open.
    func record(_ id: String, position: Double, duration: Double, markPlayedAt fraction: Double = 0.9,
                saveWithin: TimeInterval = 0) {
        let changed = state.withLock { entries in
            let before = entries[id]
            // The stop report comes after the player has closed and reads 0: keep the length known.
            let duration = duration > 0 ? duration : before?.durationSeconds ?? 0
            let played = duration > 0 && position >= duration * fraction
            let entry = Entry(positionSeconds: played ? 0 : position, durationSeconds: duration,
                              isPlayed: played || (before?.isPlayed ?? false), updatedAt: Date())
            // Paused: the same place again is no change.
            if let before, before.isPlayed == entry.isPlayed, before.durationSeconds == entry.durationSeconds,
               abs(before.positionSeconds - entry.positionSeconds) < 0.5 {
                return false
            }
            entries[id] = entry
            return true
        }
        if changed { save(within: saveWithin) }
    }

    func setPlayed(_ played: Bool, _ id: String) {
        state.withLock { entries in
            var entry = entries[id] ?? Entry(positionSeconds: 0, durationSeconds: 0, isPlayed: false, updatedAt: Date())
            entry.isPlayed = played
            entry.positionSeconds = 0
            entry.updatedAt = Date()
            entries[id] = entry
        }
        save(within: 0)
    }

    /// Forgets where `id` was left off; it stays watched or not.
    func clearPosition(_ id: String) {
        let changed = state.withLock { entries in
            guard let entry = entries[id], entry.positionSeconds != 0 else { return false }
            entries[id]?.positionSeconds = 0
            return true
        }
        if changed { save(within: 0) }
    }

    /// Every episode of an anime, by id.
    func entries(of mediaId: Int) -> [String: Entry] {
        state.withLock { $0.filter { AnimeID($0.key)?.mediaId == mediaId } }
    }

    /// Puts back the episodes that differ between two copies (Undo), leaving alone those played since.
    func replace(_ from: [String: Entry], with to: [String: Entry]) {
        state.withLock { entries in
            for id in Set(from.keys).union(to.keys) where from[id] != to[id] && entries[id] == from[id] {
                entries[id] = to[id]
            }
        }
        save(within: 0)
    }

    /// Writes changes not yet on disk, now and on this thread (the app is quitting).
    func flush() {
        writer.sync {}
        guard disk.withLock({ $0.unsaved }) else { return }
        write()
    }

    /// Episodes started but not finished (a watched one started over too), most recent first.
    func inProgress(limit: Int) -> [(id: String, entry: Entry)] {
        state.withLock { entries in
            entries.filter { $0.value.resumeSeconds > 30 }
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(limit)
                .map { ($0.key, $0.value) }
        }
    }

    /// The most recent viewing of each anime, newest first: (anime id, episode id, entry).
    func recentAnime(limit: Int) -> [(mediaId: Int, episodeId: String, entry: Entry)] {
        state.withLock { entries in
            var best: [Int: (String, Entry)] = [:]
            for (id, entry) in entries {
                guard let parsed = AnimeID(id), case .episode(let media, _) = parsed else { continue }
                if let current = best[media], current.1.updatedAt >= entry.updatedAt { continue }
                best[media] = (id, entry)
            }
            return best.sorted { $0.value.1.updatedAt > $1.value.1.updatedAt }.prefix(limit).map { ($0.key, $0.value.0, $0.value.1) }
        }
    }

    /// Writes the file unless it was written less than `within` seconds ago; then the change waits
    /// for a later save or `flush`.
    private func save(within: TimeInterval) {
        let due = disk.withLock { disk in
            disk.unsaved = true
            return Date().timeIntervalSince(disk.written) >= within
        }
        guard due else { return }
        writer.async { self.write() }
    }

    private func write() {
        guard let url else { return }
        // Marked saved before the copy is taken, so a change made meanwhile stays unsaved.
        disk.withLock { $0 = (unsaved: false, written: Date()) }
        let entries = state.withLock { $0 }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
