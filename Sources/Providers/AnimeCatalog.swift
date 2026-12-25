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
    /// ani.zip or TMDB had something new about an anime after a kept copy, or nothing, was shown of it.
    /// `object` is the AniList id; an open page about it reads its data again.
    nonisolated static let animeDataChanged = Notification.Name("BocchiPlayer.animeDataChanged")
    /// The signed-in AniList account, or what is known of it (its picture), changed.
    nonisolated static let viewerChanged = Notification.Name("BocchiPlayer.viewerChanged")
}

nonisolated extension NotificationCenter {
    /// Posts `animeDataChanged`, on the main thread.
    static func postAnimeDataChanged(_ mediaId: Int) {
        Task { @MainActor in NotificationCenter.default.post(name: .animeDataChanged, object: mediaId) }
    }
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
    /// The last edit of the list, which the next one waits for.
    private let editing = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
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
        /// When the next episode comes out, as the page itself said: then it is asked again. `media` can
        /// have a list's newer one.
        var airsAt: Int?

        init(_ media: ALMedia, full: Bool, fetched: Date) {
            self.media = media
            self.full = full
            self.fetched = fetched
            listFetched = fetched
            airsAt = media.nextAiringEpisode?.airingAt
        }

        /// Takes what a list answer, which has fewer fields, knows better.
        mutating func update(from listed: ALMedia) {
            media.nextAiringEpisode = listed.nextAiringEpisode
            media.episodes = listed.episodes ?? media.episodes
            media.status = listed.status ?? media.status
        }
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
        AppConstants.Offline.cacheFolder.appendingPathComponent("AniList", isDirectory: true)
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

    /// What is known about `id` without asking AniList: its page, else the shorter copy of a list or search.
    func cached(_ id: Int) -> ALMedia? {
        (knownPage(id) ?? keptPage(id))?.media ?? inMemory(id)
    }

    /// What is in memory about `id`, for a card or a page being opened: `cached` may read a file.
    func inMemory(_ id: Int) -> ALMedia? { known.withLock { $0[id]?.media } }

    /// The full entry (relations, schedule, recommendations). Kept for `maxAge`, and no longer once
    /// its next episode has aired.
    @concurrent func media(_ id: Int, maxAge: TimeInterval = BocchiConstants.Cache.media, policy: CachePolicy = .fresh) async throws -> ALMedia {
        if policy == .fresh, let page = knownPage(id) ?? keptPage(id),
           isFresh(page, maxAge: maxAge), !isGoneFromLists(page) {
            return page.media
        }
        let key = mediaKey(id)
        do {
            return try await shared(key) {
                try await self.client.media(id: id)
            } received: { fresh, asked in
                self.remember([fresh], full: true, fetched: asked)
                let page = self.current(fresh, asked: asked)
                self.store(key, page, fetched: asked)
                return page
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

    private func isFresh(_ page: Known, maxAge: TimeInterval) -> Bool {
        let current = now()
        guard current.timeIntervalSince(page.fetched) < maxAge else { return false }
        // The episode it was waiting for is out: its episodes and schedule have moved on.
        if let airsAt = page.airsAt, TimeInterval(airsAt) < current.timeIntervalSince1970 { return false }
        return true
    }

    /// One page of a search.
    func search(_ search: ALSearch, page: Int = 1, perPage: Int = 50, policy: CachePolicy = .fresh) async throws
        -> (media: [ALMedia], hasNextPage: Bool) {
        let result = try await query(searchKey(search, page: page, perPage: perPage), maxAge: Self.maxAge(of: search), policy: policy) {
            let result = try await self.client.page(search, page: page, perPage: perPage)
            return Page(media: result.media, hasNextPage: result.hasNextPage)
        } received: { page, asked in
            self.remember(page.media, full: false, fetched: asked)
            return Page(media: page.media.map { self.current($0, asked: asked) }, hasNextPage: page.hasNextPage)
        } shown: { page, fetched in
            Page(media: self.shown(page.media, fetched: fetched), hasNextPage: page.hasNextPage)
        }
        return (result.media, result.hasNextPage)
    }

    /// The kept answer to a search, however old, without asking AniList.
    func cachedSearch(_ search: ALSearch, page: Int = 1, perPage: Int = 50) -> [ALMedia]? {
        kept(searchKey(search, page: page, perPage: perPage), as: Page.self).map { shown($0.value.media, fetched: $0.fetched) }
    }

    /// Whether the kept answer is still young enough not to ask again.
    func hasFreshSearch(_ search: ALSearch) -> Bool {
        guard let hit = kept(searchKey(search, page: 1, perPage: 50), as: Page.self) else { return false }
        return now().timeIntervalSince(hit.fetched) < Self.maxAge(of: search)
    }

    private static func maxAge(of search: ALSearch) -> TimeInterval {
        (search.search ?? "").isEmpty ? BocchiConstants.Cache.browse : BocchiConstants.Cache.textSearch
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
        } received: { lists, asked in
            self.remember(lists.values.flatMap { $0 }, full: false, fetched: asked)
            return self.withNewerChanges(lists, asked: asked)
        } shown: { lists, fetched in
            self.rememberKept(lists.values.flatMap { $0 }, fetched: fetched)
            return lists
        }
        return stored.compactMapKeys(ALListStatus.init(rawValue:))
    }

    /// The kept lists, however old, without asking AniList.
    func cachedLists() -> [ALListStatus: [ALMedia]]? {
        guard let lists = keptLists() else { return nil }
        rememberKept(lists.value.values.flatMap { $0 }, fetched: lists.fetched)
        return lists.value.compactMapKeys(ALListStatus.init(rawValue:))
    }

    /// Episodes airing in a span. A week that is over is kept for a day; the current one for an hour.
    func schedule(from: Date, to: Date, policy: CachePolicy = .fresh) async throws -> [ALScheduleEntry] {
        let key = "schedule-\(viewer?.id ?? 0)-\(Int(from.timeIntervalSince1970) / 3600)-\(Int(to.timeIntervalSince1970) / 3600)"
        let maxAge = to < now() ? BocchiConstants.Cache.pastSchedule : BocchiConstants.Cache.schedule
        return try await query(key, maxAge: maxAge, policy: policy) {
            try await self.client.schedule(from: from, to: to)
        } received: { entries, asked in
            self.remember(entries.map(\.media), full: false, fetched: asked)
            return entries.map { entry in
                var entry = entry
                entry.media = self.current(entry.media, asked: asked)
                return entry
            }
        } shown: { entries, fetched in
            zip(entries, self.shown(entries.map(\.media), fetched: fetched)).map { entry, media in
                var entry = entry
                entry.media = media
                return entry
            }
        }
    }

    // MARK: - Changes

    /// Who asked for a list change: the user, or watching.
    enum ChangeSource { case user, watching }

    /// What an edit does to the entry, once it is known.
    enum ListAction { case change(AniListClient.EntryChange), remove, nothing }

    /// What AniList had right before an edit, and has after it.
    struct ListEdit: Equatable, Sendable {
        var before: ALListEntry?
        var after: ALListEntry?
    }

    /// The one way to change the user's list. Asks AniList for the entry as it is now, lets `decide`
    /// say what to do with it, and does that; edits run one at a time. Kept copies can be hours old,
    /// so an edit worked out from one could undo what was watched somewhere else since. Nothing is
    /// sent when AniList can't say what it has.
    /// - Returns: nil when nothing had to change.
    @discardableResult
    func edit(_ mediaId: Int, by source: ChangeSource,
              _ decide: @escaping @Sendable (ALMedia) throws -> ListAction) async throws -> ListEdit? {
        guard let account = viewer?.id else { throw ListChangeRefused.notSignedIn }
        let edit = editing.withLock { last in
            let previous = last
            let edit = Task {
                await previous?.value
                return try await self.runEdit(mediaId, account: account, by: source, decide)
            }
            last = Task { _ = try? await edit.value }
            return edit
        }
        return try await edit.value
    }

    private func runEdit(_ mediaId: Int, account: Int, by source: ChangeSource,
                         _ decide: @Sendable (ALMedia) throws -> ListAction) async throws -> ListEdit? {
        guard viewer?.id == account else { throw ListChangeRefused.accountChanged }
        // Asked on its own: a request already on its way may be from before the last edit.
        let asked = now()
        let media = try await client.media(id: mediaId)
        guard viewer?.id == account else { throw ListChangeRefused.accountChanged }
        remember([media], full: true, fetched: asked)
        store(mediaKey(mediaId), media, fetched: asked)
        do {
            switch try decide(media) {
            case .change(let change):
                if source == .watching, ListProgress.takesAway(change, from: media.mediaListEntry) {
                    Log.network.error("Refused a list change that would lower what AniList has")
                    throw ListChangeRefused.takesAway
                }
                let entry = try await client.saveEntry(mediaId: mediaId, change)
                if viewer?.id == account { update(mediaId) { $0.mediaListEntry = entry } }
                return ListEdit(before: media.mediaListEntry, after: entry)
            case .remove:
                if let entry = media.mediaListEntry { try await client.deleteEntry(entryId: entry.id) }
                if viewer?.id == account { update(mediaId) { $0.mediaListEntry = nil } }
                return media.mediaListEntry.map { ListEdit(before: $0, after: nil) }
            case .nothing:
                update(mediaId) { $0.mediaListEntry = media.mediaListEntry }
                return nil
            }
        } catch {
            // Nothing was changed, but the pages can show what AniList has.
            if viewer?.id == account { update(mediaId) { $0.mediaListEntry = media.mediaListEntry } }
            throw error
        }
    }

    func setFavourite(_ favourite: Bool, mediaId: Int) async throws {
        let account = viewer?.id
        let current = cached(mediaId)?.isFavourite ?? false
        guard current != favourite else { return }
        try await client.toggleFavourite(mediaId: mediaId)
        guard viewer?.id == account else { return }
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
        patchAnswers(mediaId, change)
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

    /// The same for the kept searches and schedules it is in, so they are right after a launch too.
    private func patchAnswers(_ mediaId: Int, _ change: (inout ALMedia) -> Void) {
        for (key, kept) in memory.withLock({ $0 }) {
            if var page = kept.value as? Page, let index = page.media.firstIndex(where: { $0.id == mediaId }) {
                change(&page.media[index])
                store(key, page, fetched: kept.fetched)
            } else if var entries = kept.value as? [ALScheduleEntry], entries.contains(where: { $0.media.id == mediaId }) {
                for index in entries.indices where entries[index].media.id == mediaId { change(&entries[index].media) }
                store(key, entries, fetched: kept.fetched)
            }
        }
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
    /// A kept answer is returned as `shown` makes it: list state can have changed since.
    private func query<T: Codable & Sendable>(_ key: String, maxAge: TimeInterval, policy: CachePolicy,
                                              fetch: @escaping @Sendable () async throws -> T,
                                              received: @escaping @Sendable (T, Date) -> T,
                                              shown: (T, Date) -> T) async throws -> T {
        if policy == .fresh, let hit = kept(key, as: T.self), now().timeIntervalSince(hit.fetched) < maxAge {
            return shown(hit.value, hit.fetched)
        }
        do {
            return try await shared(key, fetch) { value, asked in
                let value = received(value, asked)
                self.store(key, value, fetched: asked)
                return value
            }
        } catch {
            if !(error is CancellationError), let hit = kept(key, as: T.self) { return shown(hit.value, hit.fetched) }
            throw error
        }
    }

    /// Runs `work` once for everyone asking for `key` while it runs. It runs on its own, so a page
    /// that goes away doesn't cancel what another page is waiting for. `received` keeps the answer,
    /// dated by when it was asked for: a change made while it was on its way is newer. One that
    /// comes after the account changed is for the other account, and is dropped.
    private func shared<T: Sendable>(_ key: String, _ work: @escaping @Sendable () async throws -> T,
                                     received: @escaping @Sendable (T, Date) -> T) async throws -> T {
        let account = viewer?.id
        let task = inFlight.withLock { tasks -> Task<any Sendable, any Error> in
            if let running = tasks[key] { return running }
            let task = Task<any Sendable, any Error>(priority: .userInitiated) {
                defer { self.inFlight.withLock { _ = $0.removeValue(forKey: key) } }
                let asked = self.now()
                let value = try await work()
                guard self.viewer?.id == account else { throw CancellationError() }
                return received(value, asked)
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

    /// `media` from an answer asked for at `asked`, with the list state known since, if any is newer.
    private func current(_ media: ALMedia, asked: Date) -> ALMedia {
        guard let newer = known.withLock({ $0[media.id] }), newer.listFetched > asked else { return media }
        var media = media
        media.mediaListEntry = newer.media.mediaListEntry
        media.isFavourite = newer.media.isFavourite ?? media.isFavourite
        return media
    }

    /// Entries of a kept answer as they are shown: with the newest list state.
    private func shown(_ media: [ALMedia], fetched: Date) -> [ALMedia] {
        rememberKept(media, fetched: fetched)
        return media.map { current($0, asked: fetched) }
    }

    /// Entries of a kept answer nothing newer is known about: after a launch, all of them. A page opened
    /// from a card starts with what is known (`AnimeServer.knownPage`).
    private func rememberKept(_ media: [ALMedia], fetched: Date) {
        let unknown = known.withLock { known in media.filter { known[$0.id].map { $0.fetched < fetched } ?? true } }
        if !unknown.isEmpty { remember(unknown, full: false, fetched: fetched) }
    }

    /// The lists asked for at `asked`, with the entries changed since where they belong now.
    private func withNewerChanges(_ lists: [String: [ALMedia]], asked: Date) -> [String: [ALMedia]] {
        let newer = known.withLock { $0.values.filter { $0.listFetched > asked }.map(\.media) }
        guard !newer.isEmpty else { return lists }
        let ids = Set(newer.map(\.id))
        var lists = lists.mapValues { $0.filter { !ids.contains($0.id) } }
        for media in newer {
            if let status = media.mediaListEntry?.status { lists[status.rawValue, default: []].insert(media, at: 0) }
        }
        return lists
    }

    private func remember(_ media: [ALMedia], full: Bool, fetched: Date) {
        known.withLock { known in
            for m in media {
                guard let existing = known[m.id] else {
                    known[m.id] = Known(m, full: full, fetched: fetched)
                    continue
                }
                var entry = Known(m, full: full, fetched: fetched)
                if existing.full, !full {
                    entry = existing
                    entry.update(from: m)
                } else if full, !existing.full, existing.fetched > fetched {
                    // A kept page, read after a newer list.
                    entry.update(from: existing.media)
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

/// A list change that was not made. Not worth sending again.
nonisolated enum ListChangeRefused: LocalizedError, ServerRefusing {
    /// It would have lowered the entry without the user asking.
    case takesAway
    /// AniList has something else than the user was shown.
    case changedElsewhere
    /// It waited to be sent, and the entry was changed since.
    case superseded
    case accountChanged, notSignedIn

    var isRefusal: Bool { true }
    var errorDescription: String? {
        switch self {
        case .takesAway: "The change would have lowered your progress on AniList."
        case .changedElsewhere: "This anime's list entry has changed on AniList since."
        case .superseded: "The list entry was changed after this change was made."
        case .accountChanged: "The change was made with another AniList account."
        case .notSignedIn: "You aren't signed in to AniList."
        }
    }
}
