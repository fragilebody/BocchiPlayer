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
//  Answers carry the user's own list state (status, progress, rating), so each is kept for the
//  account it was asked as. An entry comes in several answers (its page, the lists, a search): the
//  newest one says what its list state is.
//

import Foundation
import CryptoKit
import os
import KitaCore

extension Notification.Name {
    /// An entry changed (list status, progress, favourite). `object` is the AniList id.
    nonisolated static let animeChanged = Notification.Name("BocchiPlayer.animeChanged")
    /// An episode shown on Home came out generic ("Episode 11", the show's banner) and its title or
    /// picture has come in since (`AnimeServer.episodeItems`).
    nonisolated static let episodeDataChanged = Notification.Name("BocchiPlayer.episodeDataChanged")
    /// The signed-in AniList account, or what is known of it (its picture), changed.
    nonisolated static let viewerChanged = Notification.Name("BocchiPlayer.viewerChanged")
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
    /// Entries by id.
    private let known = OSAllocatedUnfairLock(initialState: [Int: Known]())
    /// Kept answers by key, decoded, with when they were fetched.
    private let memory = OSAllocatedUnfairLock(initialState: [String: (value: any Sendable, fetched: Date)]())
    /// Requests on their way, by key, so a second caller waits for the first one's answer.
    private let inFlight = OSAllocatedUnfairLock(initialState: [String: Task<any Sendable, any Error>]())
    private let viewerState = OSAllocatedUnfairLock<ALViewer?>(initialState: nil)
    /// Writes one at a time, so the last change to a file is the one that stays.
    private let writer = DispatchQueue(label: "AnimeCatalog.writer", qos: .utility)

    private struct Known {
        var media: ALMedia
        /// It has the full page's fields.
        var full: Bool
        var fetched: Date
        /// When its list state was fetched or changed; later than `fetched` when that came in a list.
        var listFetched: Date
    }

    init(client: AniListClient = .shared, aniZip: AniZipClient = .shared, folder: URL? = AnimeCatalog.defaultFolder,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.aniZip = aniZip
        self.folder = folder
        self.now = now
        if let folder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            Self.removeUnownedFiles(in: folder)
        }
    }

    /// Pages and schedules kept before they were filed by account: whose list state they carry isn't known.
    private static func removeUnownedFiles(in folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.wholeMatch(of: /media-\d+\.json|schedule-\d+-\d+\.json/) != nil {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static var defaultFolder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
            .appendingPathComponent("AniList", isDirectory: true)
    }

    // MARK: - Account

    var viewer: ALViewer? {
        get { viewerState.withLock { $0 } }
        set {
            let old = viewerState.withLock { viewer in
                defer { viewer = newValue }
                return viewer
            }
            guard old != newValue else { return }
            // What was known carries the other account's list state.
            if old?.id != newValue?.id { known.withLock { $0.removeAll() } }
            // Only AniList's full answer: `restore` has just the id and name.
            if let newValue, newValue.avatar != nil { keep(viewerKey(newValue.id), newValue) }
            NotificationCenter.default.post(name: .viewerChanged, object: nil)
        }
    }

    /// Signed in as this account, with what AniList said about it last time (its picture), so
    /// nothing waits for it to be asked again.
    func restoreViewer(id: Int, name: String) {
        guard viewer?.id != id else { return }
        viewer = kept(viewerKey(id), as: ALViewer.self)?.value ?? ALViewer(id: id, name: name)
    }

    private func viewerKey(_ id: Int) -> String { "viewer-\(id)" }
    private func mediaKey(_ id: Int) -> String { "media-\(viewer?.id ?? 0)-\(id)" }

    var isSignedIn: Bool { viewer != nil }

    // MARK: - Entries

    /// What is known about `id` without asking AniList.
    func cached(_ id: Int) -> ALMedia? {
        known.withLock({ $0[id]?.media }) ?? keptPage(id)?.media
    }

    /// The full entry (relations, schedule, recommendations). Kept for `maxAge`, and no longer once
    /// its next episode has aired.
    func media(_ id: Int, maxAge: TimeInterval = BocchiConstants.Cache.media, policy: CachePolicy = .fresh) async throws -> ALMedia {
        if policy == .fresh, let page = knownPage(id) ?? keptPage(id),
           isFresh(page.media, fetched: page.fetched, maxAge: maxAge), !isGoneFromLists(page) {
            return page.media
        }
        let key = mediaKey(id)
        do {
            return try await shared(key) {
                try await self.client.media(id: id)
            } received: { fresh in
                self.remember([fresh], full: true, fetched: self.now())
                self.keep(key, fresh)
            }
        } catch {
            if !(error is CancellationError), let page = knownPage(id) ?? keptPage(id) { return page.media }
            throw error
        }
    }

    private func knownPage(_ id: Int) -> Known? {
        known.withLock { $0[id] }.flatMap { $0.full ? $0 : nil }
    }

    /// The kept page, now known, with the list state of the lists when those are newer.
    private func keptPage(_ id: Int) -> Known? {
        guard let stored = kept(mediaKey(id), as: ALMedia.self) else { return nil }
        if let lists = keptLists(), lists.fetched > stored.fetched,
           let listed = lists.value.values.lazy.compactMap({ $0.first { $0.id == id } }).first {
            remember([listed], full: false, fetched: lists.fetched)
        }
        remember([stored.value], full: true, fetched: stored.fetched)
        return knownPage(id)
    }

    /// Its page says it is on a list, but the lists fetched since don't have it: it was taken off
    /// somewhere else, or is hidden from the lists. Only its page can say.
    private func isGoneFromLists(_ page: Known) -> Bool {
        guard page.media.mediaListEntry != nil, let lists = keptLists(), lists.fetched > page.listFetched else { return false }
        return !lists.value.values.contains { $0.contains { $0.id == page.media.id } }
    }

    private func keptLists() -> (value: [String: [ALMedia]], fetched: Date)? {
        viewer.flatMap { kept("lists-\($0.id)", as: [String: [ALMedia]].self) }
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
        keptLists()?.value.compactMapKeys(ALListStatus.init(rawValue:))
    }

    /// Episodes airing in a span. A week that is over is kept for a day; the current one for an hour.
    func schedule(from: Date, to: Date, policy: CachePolicy = .fresh) async throws -> [ALScheduleEntry] {
        let key = "schedule-\(viewer?.id ?? 0)-\(Int(from.timeIntervalSince1970) / 3600)-\(Int(to.timeIntervalSince1970) / 3600)"
        let maxAge = to < now() ? BocchiConstants.Cache.pastSchedule : BocchiConstants.Cache.schedule
        return try await query(key, maxAge: maxAge, policy: policy) {
            try await self.client.schedule(from: from, to: to)
        } received: { self.remember($0.map(\.media), full: false, fetched: self.now()) }
    }

    // MARK: - Changes

    /// Who asked for a list change: the user, or watching.
    enum ChangeSource { case user, watching }

    /// Saves a list change and updates every copy of the entry. Every change goes through here, and
    /// one that takes something away (`ListProgress.takesAway`) is refused unless the user made it.
    @discardableResult
    func save(_ change: AniListClient.EntryChange, mediaId: Int, by source: ChangeSource) async throws -> ALListEntry {
        if source == .watching, ListProgress.takesAway(change, from: cached(mediaId)?.mediaListEntry) {
            Log.network.error("Refused a list change that would lower what AniList has")
            throw ListChangeRefused()
        }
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
        if let stored = kept(mediaKey(mediaId), as: ALMedia.self) {
            var page = stored.value
            change(&page)
            store(mediaKey(mediaId), page, fetched: stored.fetched)
        }
        let changed: ALMedia? = known.withLock { known in
            guard var entry = known[mediaId] else { return nil }
            change(&entry.media)
            entry.listFetched = now()
            known[mediaId] = entry
            return entry.media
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
        if let folder {
            // After the writes on their way, which would put files back.
            writer.sync {
                try? FileManager.default.removeItem(at: folder)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }
        // The account isn't something to fetch again: it is still signed in.
        if let viewer, viewer.avatar != nil { keep(viewerKey(viewer.id), viewer) }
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
            return try await shared(key, fetch) { value in
                received(value)
                self.keep(key, value)
            }
        } catch {
            if !(error is CancellationError), let hit = kept(key, as: T.self) { return hit.value }
            throw error
        }
    }

    /// Runs `work` once for everyone asking for `key` while it runs. It runs on its own, so a page
    /// that goes away doesn't cancel what another page is waiting for. `received` keeps the answer;
    /// one that comes after the account changed is for the other account, and is dropped.
    private func shared<T: Sendable>(_ key: String, _ work: @escaping @Sendable () async throws -> T,
                                     received: @escaping @Sendable (T) -> Void) async throws -> T {
        let account = viewer?.id
        let task = inFlight.withLock { tasks -> Task<any Sendable, any Error> in
            if let running = tasks[key] { return running }
            let task = Task<any Sendable, any Error>(priority: .userInitiated) {
                defer { self.inFlight.withLock { _ = $0.removeValue(forKey: key) } }
                let value = try await work()
                guard self.viewer?.id == account else { throw CancellationError() }
                received(value)
                return value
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
        writer.async {
            if let data = try? JSONEncoder().encode(envelope) { try? data.write(to: url, options: .atomic) }
        }
    }

    private func remember(_ media: [ALMedia], full: Bool, fetched: Date) {
        known.withLock { known in
            for m in media {
                guard let existing = known[m.id] else {
                    known[m.id] = Known(media: m, full: full, fetched: fetched, listFetched: fetched)
                    continue
                }
                var entry = Known(media: m, full: full, fetched: fetched, listFetched: fetched)
                if existing.full, !full {
                    // A list answer has fewer fields: keep the page's, take the fresher ones.
                    entry = existing
                    entry.media.nextAiringEpisode = m.nextAiringEpisode
                    entry.media.episodes = m.episodes ?? existing.media.episodes
                    entry.media.status = m.status ?? existing.media.status
                }
                let newest = fetched >= existing.listFetched ? m : existing.media
                entry.media.mediaListEntry = newest.mediaListEntry
                entry.media.isFavourite = newest.isFavourite ?? existing.media.isFavourite
                entry.listFetched = max(fetched, existing.listFetched)
                known[m.id] = entry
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

/// A change that would have taken progress away without the user asking. Not worth sending again.
nonisolated struct ListChangeRefused: LocalizedError, ServerRefusing {
    var isRefusal: Bool { true }
    var errorDescription: String? { "The change would have lowered your progress on AniList." }
}
