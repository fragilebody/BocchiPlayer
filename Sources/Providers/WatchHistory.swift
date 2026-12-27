//
//  WatchHistory.swift
//  BocchiPlayer
//
//  Where each episode was left off and when it was played, kept on this device: AniList counts episodes
//  watched but has neither. A guest's watched episodes live here too.
//

import Foundation
import os

nonisolated final class WatchHistory: @unchecked Sendable {
    static let shared = WatchHistory()

    struct Entry: Codable, Equatable, Sendable {
        var positionSeconds: Double
        var durationSeconds: Double
        var isPlayed: Bool
        /// The last change of any kind: played, marked, cleared.
        var updatedAt: Date
        /// nil only in a file from before this was kept (`converted`).
        var viewing: Viewing? = Viewing()
        /// For the user's other devices (`SyncedHistory`): when it was changed, if that isn't `updatedAt`, which
        /// doesn't move when a position is cleared and goes back with Undo.
        var changedAt: Date?

        /// What the History page shows.
        struct Viewing: Codable, Equatable, Sendable {
            /// When it was last played past `WatchHistory.viewingThreshold`; marking it doesn't count.
            var at: Date?
            /// Taken off the History page, until it is played again.
            var isHidden = false
        }

        /// Where to go on from: 0 once watched, unless it was started over since. An episode counts
        /// as watched a little before its end, so a stop in the credits isn't a new start.
        var resumeSeconds: Double {
            guard isPlayed else { return positionSeconds }
            return positionSeconds < durationSeconds * 0.8 ? positionSeconds : 0
        }

        /// An entry from before `viewing` was kept: only playing gave it a length, and its last change
        /// is the best guess at when.
        var converted: Entry {
            guard viewing == nil else { return self }
            var entry = self
            let wasPlayed = durationSeconds > 0 && (isPlayed || positionSeconds >= WatchHistory.viewingThreshold)
            entry.viewing = Viewing(at: wasPlayed ? updatedAt : nil)
            return entry
        }

        /// Says nothing. Kept as Undo removed something another device may have.
        var isBlank: Bool { positionSeconds == 0 && durationSeconds == 0 && !isPlayed && viewing?.at == nil }

        /// The same but for what History shows.
        func isSame(as other: Entry?) -> Bool {
            var other = other
            other?.viewing = viewing
            other?.changedAt = changedAt
            return self == other
        }
    }

    /// How far into an episode playing it makes it part of the history, in seconds.
    static let viewingThreshold: Double = 30

    /// A copy to read without locking.
    struct Snapshot: Sendable {
        var entries: [String: Entry]
        func entry(_ id: String) -> Entry? { entries[id] }
    }

    private let url: URL?
    private let state: OSAllocatedUnfairLock<[String: Entry]>
    /// Changes not yet on disk, and when the file was last written (`save(within:)`).
    private let disk = OSAllocatedUnfairLock(initialState: (unsaved: false, written: Date.distantPast))
    private let listener = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    /// Writes one at a time, in order.
    private let writer = DispatchQueue(label: "WatchHistory.writer", qos: .utility)

    /// - Parameter url: nil keeps it in memory only (tests).
    init(url: URL? = WatchHistory.defaultURL) {
        self.url = url
        var loaded: [String: Entry] = [:]
        if let url, let data = try? Data(contentsOf: url) {
            loaded = ((try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]).mapValues(\.converted)
        }
        state = OSAllocatedUnfairLock(initialState: loaded)
    }

    static var defaultURL: URL? {
        #if DEBUG
        // A test library comes with a history of its own.
        if let folder = DebugLibrary.folder { return folder.appendingPathComponent("watch-history.json") }
        #endif
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("watch-history.json")
    }

    var snapshot: Snapshot { Snapshot(entries: state.withLock { $0.filter { !$0.value.isBlank } }) }

    func entry(_ id: String) -> Entry? { state.withLock { $0[id] }.flatMap { $0.isBlank ? nil : $0 } }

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
            let now = Date()
            let viewing = played || position >= Self.viewingThreshold ? Entry.Viewing(at: now) : before?.viewing ?? Entry.Viewing()
            let entry = Entry(positionSeconds: played ? 0 : position, durationSeconds: duration,
                              isPlayed: played || (before?.isPlayed ?? false), updatedAt: now, viewing: viewing)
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
            entry.changedAt = nil
            entries[id] = entry
        }
        save(within: 0)
    }

    /// Forgets where `id` was left off; it stays watched or not.
    func clearPosition(_ id: String) {
        let changed = state.withLock { entries in
            guard let entry = entries[id], entry.positionSeconds != 0 else { return false }
            entries[id]?.positionSeconds = 0
            entries[id]?.changedAt = Date()
            return true
        }
        if changed { save(within: 0) }
    }

    /// Every episode of an anime, by id.
    func entries(of mediaId: Int) -> [String: Entry] {
        state.withLock { $0.filter { !$0.value.isBlank && AnimeID($0.key)?.mediaId == mediaId } }
    }

    /// Puts back the episodes that differ between two copies (Undo), leaving alone those played since.
    func replace(_ from: [String: Entry], with to: [String: Entry]) {
        state.withLock { entries in
            for id in Set(from.keys).union(to.keys) where from[id] != to[id] {
                let current = entries[id].flatMap { $0.isBlank ? nil : $0 }
                guard current?.isSame(as: from[id]) ?? (from[id] == nil) else { continue }
                // Not taken out: another device would bring it back.
                let now = Date()
                entries[id] = to[id] ?? Entry(positionSeconds: 0, durationSeconds: 0, isPlayed: false, updatedAt: now)
                entries[id]?.changedAt = now
                // Taken off the History page meanwhile: that stays.
                if let current { entries[id]?.viewing = current.viewing }
            }
        }
        save(within: 0)
    }

    // MARK: - History page

    /// The episodes played here and when, latest first.
    var viewings: [(id: String, entry: Entry, at: Date)] {
        state.withLock { $0 }
            .compactMap { id, entry in
                guard let viewing = entry.viewing, !viewing.isHidden, let at = viewing.at else { return nil }
                return (id, entry, at)
            }
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    /// Takes episodes off the History page (nil: all of them). They stay watched, or where they were left off.
    func hideViewings(_ ids: Set<String>? = nil) {
        state.withLock { entries in
            for id in entries.keys where ids?.contains(id) ?? true { entries[id]?.viewing?.isHidden = true }
        }
        save(within: 0)
    }

    // MARK: - The user's other devices

    /// Called after every change made here, on any thread. Not for what `merge` brought.
    func onChange(_ call: (@Sendable () -> Void)?) { listener.withLock { $0 = call } }

    /// Everything, blank entries too.
    var all: [String: Entry] { state.withLock { $0 } }

    /// Takes in what other devices have.
    /// - Returns: Whether anything is different now.
    func merge(_ incoming: [String: Entry]) -> Bool {
        let changed = state.withLock { entries in
            let before = entries
            for (id, entry) in incoming { entries[id] = entries[id].map { $0.merged(with: entry) } ?? entry }
            return entries != before
        }
        if changed { save(within: 0, isOwn: false) }
        return changed
    }

    // MARK: - Disk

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
            for (id, entry) in entries where !entry.isBlank {
                guard let parsed = AnimeID(id), case .episode(let media, _) = parsed else { continue }
                if let current = best[media], current.1.updatedAt >= entry.updatedAt { continue }
                best[media] = (id, entry)
            }
            return best.sorted { $0.value.1.updatedAt > $1.value.1.updatedAt }.prefix(limit).map { ($0.key, $0.value.0, $0.value.1) }
        }
    }

    /// Writes the file unless it was written less than `within` seconds ago; then the change waits
    /// for a later save or `flush`.
    private func save(within: TimeInterval, isOwn: Bool = true) {
        if isOwn { listener.withLock { $0 }?() }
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
