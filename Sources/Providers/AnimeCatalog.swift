//
//  AnimeCatalog.swift
//  BocchiPlayer
//
//  AniList, remembered. Every answer is kept (in memory, and on disk with when it was fetched) and
//  is used as it is while it is younger than its time limit (`BocchiConstants.Cache`); past that,
//  AniList is asked again, and when AniList can't answer the kept copy is used anyway. Two callers
//  asking the same thing at once share one request. Changes the user makes patch the kept copies
//  instead of throwing them away. Pages and `AnimeServer` all go through here.
//

import Foundation
import CryptoKit
import os

extension Notification.Name {
    /// An entry changed (list status, progress, favourite). `object` is the AniList id.
    nonisolated static let animeChanged = Notification.Name("BocchiPlayer.animeChanged")
    /// An episode shown on Home came out generic ("Episode 11", the show's banner) and its title or
    /// picture has come in since (`AnimeServer.episodeItems`).
    nonisolated static let episodeDataChanged = Notification.Name("BocchiPlayer.episodeDataChanged")
}

/// Whether a kept answer may be used.
nonisolated enum CachePolicy: Sendable {
    /// The kept answer while it is younger than its time limit, else AniList.
    case fresh
    /// AniList now (an explicit refresh); the kept answer only when AniList fails.
    case refresh
}

nonisolated final class AnimeCatalog: @unchecked Sendable {
    static let shared = AnimeCatalog()

    let client: AniListClient
    let aniZip: AniZipClient
    private let folder: URL?
    private let now: @Sendable () -> Date
    /// Entries by id, with whether they carry the full page's fields and when they were fetched.
    private let known = OSAllocatedUnfairLock(initialState: [Int: (media: ALMedia, full: Bool, fetched: Date)]())
    /// Kept answers by key, decoded, with when they were fetched.
    private let memory = OSAllocatedUnfairLock(initialState: [String: (value: any Sendable, fetched: Date)]())
    /// Requests on their way, by key, so a second caller waits for the first one's answer.
    private let inFlight = OSAllocatedUnfairLock(initialState: [String: Task<any Sendable, any Error>]())
    private let viewerState = OSAllocatedUnfairLock<ALViewer?>(initialState: nil)

    init(client: AniListClient = .shared, aniZip: AniZipClient = .shared, folder: URL? = AnimeCatalog.defaultFolder,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.aniZip = aniZip
        self.folder = folder
        self.now = now
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    static var defaultFolder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
            .appendingPathComponent("AniList", isDirectory: true)
    }

    // MARK: - Account

    var viewer: ALViewer? {
        get { viewerState.withLock { $0 } }
        set { viewerState.withLock { $0 = newValue } }
    }

    var isSignedIn: Bool { viewer != nil }

    // MARK: - Entries

    /// What is known about `id` without asking AniList.
    func cached(_ id: Int) -> ALMedia? {
        if let hit = known.withLock({ $0[id]?.media }) { return hit }
        guard let stored = kept("media-\(id)", as: ALMedia.self) else { return nil }
        remember([stored.value], full: true, fetched: stored.fetched)
        return stored.value
    }

    /// The full entry (relations, schedule, recommendations). Kept for `maxAge`, and no longer once
    /// its next episode has aired.
    func media(_ id: Int, maxAge: TimeInterval = BocchiConstants.Cache.media, policy: CachePolicy = .fresh) async throws -> ALMedia {
        if policy == .fresh {
            if let hit = known.withLock({ $0[id] }), hit.full, isFresh(hit.media, fetched: hit.fetched, maxAge: maxAge) {
                return hit.media
            }
            if let stored = kept("media-\(id)", as: ALMedia.self), isFresh(stored.value, fetched: stored.fetched, maxAge: maxAge) {
                remember([stored.value], full: true, fetched: stored.fetched)
                return stored.value
            }
        }
        do {
            return try await shared("media-\(id)") {
                let fresh = try await self.client.media(id: id)
                self.remember([fresh], full: true, fetched: self.now())
                self.keep("media-\(id)", fresh)
                return fresh
            }
        } catch {
            if !(error is CancellationError), let stored = kept("media-\(id)", as: ALMedia.self) { return stored.value }
            throw error
        }
    }

    private func isFresh(_ media: ALMedia, fetched: Date, maxAge: TimeInterval) -> Bool {
        let current = now()
        guard current.timeIntervalSince(fetched) < maxAge else { return false }
        // The episode it was waiting for is out: its episodes and schedule have moved on.
        if let airingAt = media.nextAiringEpisode?.airingAt, TimeInterval(airingAt) < current.timeIntervalSince1970 { return false }
        return true
    }

    /// One page of a search.
    func search(_ search: ALSearch, page: Int = 1, perPage: Int = 50, policy: CachePolicy = .fresh) async throws
        -> (media: [ALMedia], hasNextPage: Bool) {
        let isText = !(search.search ?? "").isEmpty
        let maxAge = isText ? BocchiConstants.Cache.textSearch : BocchiConstants.Cache.browse
        let result = try await query(searchKey(search, page: page, perPage: perPage), maxAge: maxAge, policy: policy) {
            let result = try await self.client.page(search, page: page, perPage: perPage)
            return Page(media: result.media, hasNextPage: result.hasNextPage)
        } received: { self.remember($0.media, full: false, fetched: self.now()) }
        return (result.media, result.hasNextPage)
    }

    /// The kept answer to a search, however old, without asking AniList.
    func cachedSearch(_ search: ALSearch, page: Int = 1, perPage: Int = 50) -> [ALMedia]? {
        kept(searchKey(search, page: page, perPage: perPage), as: Page.self)?.value.media
    }

    private func searchKey(_ search: ALSearch, page: Int, perPage: Int) -> String {
        "search-" + Self.hash("\(search.cacheKey)|\(page)|\(perPage)|\(viewer?.id ?? 0)")
    }

    /// The signed-in user's lists, by status (empty for a guest).
    func lists(policy: CachePolicy = .fresh) async throws -> [ALListStatus: [ALMedia]] {
        guard let viewer else { return [:] }
        let stored = try await query("lists-\(viewer.id)", maxAge: BocchiConstants.Cache.lists, policy: policy) {
            let groups = try await self.client.userLists(userId: viewer.id)
            var out: [String: [ALMedia]] = [:]
            for group in groups {
                guard let status = group.status else { continue }
                out[status.rawValue, default: []] += group.entries.map(\.media)
            }
            return out
        } received: { self.remember($0.values.flatMap { $0 }, full: false, fetched: self.now()) }
        return stored.compactMapKeys(ALListStatus.init(rawValue:))
    }

    /// The kept lists, however old, without asking AniList.
    func cachedLists() -> [ALListStatus: [ALMedia]]? {
        guard let viewer, let stored = kept("lists-\(viewer.id)", as: [String: [ALMedia]].self) else { return nil }
        return stored.value.compactMapKeys(ALListStatus.init(rawValue:))
    }

    /// Episodes airing in a span. A week that is over is kept for a day; the current one for an hour.
    func schedule(from: Date, to: Date, policy: CachePolicy = .fresh) async throws -> [ALScheduleEntry] {
        let key = "schedule-\(Int(from.timeIntervalSince1970) / 3600)-\(Int(to.timeIntervalSince1970) / 3600)"
        let maxAge = to < now() ? BocchiConstants.Cache.pastSchedule : BocchiConstants.Cache.schedule
        return try await query(key, maxAge: maxAge, policy: policy) {
            try await self.client.schedule(from: from, to: to)
        } received: { self.remember($0.map(\.media), full: false, fetched: self.now()) }
    }

    // MARK: - Changes

    /// Saves a list change and updates every copy of the entry.
    @discardableResult
    func save(_ change: AniListClient.EntryChange, mediaId: Int) async throws -> ALListEntry {
        let entry = try await client.saveEntry(mediaId: mediaId, change)
        update(mediaId) { $0.mediaListEntry = entry }
        return entry
    }

    func removeFromList(mediaId: Int) async throws {
        guard let entryId = cached(mediaId)?.mediaListEntry?.id else { return }
        try await client.deleteEntry(entryId: entryId)
        update(mediaId) { $0.mediaListEntry = nil }
    }

    func setFavourite(_ favourite: Bool, mediaId: Int) async throws {
        let current = cached(mediaId)?.isFavourite ?? false
        guard current != favourite else { return }
        try await client.toggleFavourite(mediaId: mediaId)
        update(mediaId) { $0.isFavourite = favourite }
    }

    /// Changes the kept copies of an entry (its page and the lists) and tells the pages.
    func update(_ mediaId: Int, _ change: (inout ALMedia) -> Void) {
        let changed: ALMedia? = known.withLock { known in
            guard var entry = known[mediaId] else { return nil }
            change(&entry.media)
            known[mediaId] = entry
            return entry.media
        }
        if let changed, let stored = kept("media-\(mediaId)", as: ALMedia.self) {
            store("media-\(mediaId)", changed, fetched: stored.fetched)
        }
        patchLists(mediaId, changed: changed, change)
        NotificationCenter.default.post(name: .animeChanged, object: mediaId)
    }

    /// The entry moved to the list its status names (or out of the lists), keeping how old the
    /// lists are: what AniList would answer now, without asking it.
    private func patchLists(_ mediaId: Int, changed: ALMedia?, _ change: (inout ALMedia) -> Void) {
        guard let viewer else { return }
        let key = "lists-\(viewer.id)"
        guard let stored = kept(key, as: [String: [ALMedia]].self) else { return }
        var lists = stored.value
        var entry = changed
        for (status, media) in lists {
            guard let index = media.firstIndex(where: { $0.id == mediaId }) else { continue }
            if entry == nil {
                var copy = media[index]
                change(&copy)
                entry = copy
            }
            lists[status]?.remove(at: index)
        }
        if let entry, let status = entry.mediaListEntry?.status {
            lists[status.rawValue, default: []].insert(entry, at: 0)
        }
        store(key, lists, fetched: stored.fetched)
    }

    /// Forgets the signed-in user's kept answers (sign-out).
    func forgetAccount() {
        viewer = nil
        clearCache()
    }

    /// Forgets every kept answer, in memory and on disk (Settings ▸ Clear Cache). The sign-in stays.
    func clearCache() {
        known.withLock { $0.removeAll() }
        memory.withLock { $0.removeAll() }
        inFlight.withLock { tasks in
            tasks.values.forEach { $0.cancel() }
            tasks.removeAll()
        }
        if let folder { try? FileManager.default.removeItem(at: folder) }
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    // MARK: - Answers

    private struct Page: Codable, Sendable { var media: [ALMedia]; var hasNextPage: Bool }

    /// What is on disk: the answer and when it was fetched.
    private struct Envelope<T: Codable>: Codable {
        var fetched: Date
        var value: T
    }

    /// The kept answer for `key`, while young enough; else AniList's (shared with anyone already
    /// asking), kept with `received` run on it; else, when AniList fails, the kept one however old.
    private func query<T: Codable & Sendable>(_ key: String, maxAge: TimeInterval, policy: CachePolicy,
                                              fetch: @escaping @Sendable () async throws -> T,
                                              received: @escaping @Sendable (T) -> Void) async throws -> T {
        if policy == .fresh, let hit = kept(key, as: T.self), now().timeIntervalSince(hit.fetched) < maxAge {
            return hit.value
        }
        do {
            return try await shared(key) {
                let value = try await fetch()
                received(value)
                self.keep(key, value)
                return value
            }
        } catch {
            if !(error is CancellationError), let hit = kept(key, as: T.self) { return hit.value }
            throw error
        }
    }

    /// Runs `work` once for everyone asking for `key` while it runs. It runs on its own, so a page
    /// that goes away doesn't cancel what another page is waiting for.
    private func shared<T: Sendable>(_ key: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = inFlight.withLock { tasks -> Task<any Sendable, any Error> in
            if let running = tasks[key] { return running }
            let task = Task<any Sendable, any Error>(priority: .userInitiated) {
                defer { self.inFlight.withLock { _ = $0.removeValue(forKey: key) } }
                return try await work()
            }
            tasks[key] = task
            return task
        }
        guard let value = try await task.value as? T else { throw CancellationError() }
        return value
    }

    /// The kept answer for `key` and when it was fetched: from memory, else from disk. A file from
    /// before answers carried their date reads as old.
    private func kept<T: Codable & Sendable>(_ key: String, as: T.Type) -> (value: T, fetched: Date)? {
        if let hit = memory.withLock({ $0[key] }), let value = hit.value as? T { return (value, hit.fetched) }
        guard let folder, let data = try? Data(contentsOf: folder.appendingPathComponent(key + ".json")) else { return nil }
        let decoder = JSONDecoder()
        let found: (T, Date)
        if let envelope = try? decoder.decode(Envelope<T>.self, from: data) {
            found = (envelope.value, envelope.fetched)
        } else if let bare = try? decoder.decode(T.self, from: data) {
            found = (bare, .distantPast)
        } else {
            return nil
        }
        memory.withLock { $0[key] = (found.0, found.1) }
        return found
    }

    /// Keeps a fresh answer.
    private func keep<T: Codable & Sendable>(_ key: String, _ value: T) {
        store(key, value, fetched: now())
    }

    private func store<T: Codable & Sendable>(_ key: String, _ value: T, fetched: Date) {
        memory.withLock { $0[key] = (value, fetched) }
        guard let folder else { return }
        let url = folder.appendingPathComponent(key + ".json")
        let envelope = Envelope(fetched: fetched, value: value)
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(envelope) { try? data.write(to: url, options: .atomic) }
        }
    }

    private func remember(_ media: [ALMedia], full: Bool, fetched: Date) {
        known.withLock { known in
            for m in media {
                if let existing = known[m.id], existing.full, !full {
                    // A list answer has fewer fields: keep the page's, take the fresher list state.
                    var merged = existing.media
                    merged.mediaListEntry = m.mediaListEntry
                    merged.isFavourite = m.isFavourite ?? merged.isFavourite
                    merged.nextAiringEpisode = m.nextAiringEpisode
                    merged.episodes = m.episodes ?? merged.episodes
                    merged.status = m.status ?? merged.status
                    known[m.id] = (merged, true, existing.fetched)
                } else {
                    known[m.id] = (m, full, fetched)
                }
            }
        }
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated extension Dictionary {
    func mapKeys<K: Hashable>(_ transform: (Key) -> K) -> [K: Value] {
        Dictionary<K, Value>(uniqueKeysWithValues: map { (transform($0.key), $0.value) })
    }

    func compactMapKeys<K: Hashable>(_ transform: (Key) -> K?) -> [K: Value] {
        var out: [K: Value] = [:]
        for (k, v) in self { if let nk = transform(k) { out[nk] = v } }
        return out
    }
}
