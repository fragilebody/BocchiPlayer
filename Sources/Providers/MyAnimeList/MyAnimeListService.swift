//
//  MyAnimeListService.swift
//  BocchiPlayer
//
//  A MyAnimeList account's list as `AnimeCatalog` wants it: the entries are MyAnimeList's, the anime on them
//  are AniList's. AniList gives 50 anime a request and allows 30 requests a minute, so what it says of an
//  anime (its card) is kept, and a long list seen for the first time comes in bit by bit.
//

import Foundation
import os
import KitaCore

/// Which AniList entry is which MyAnimeList one, where AniList itself doesn't say. Both throw when that can't be
/// found out now, which is not the same as there being none.
nonisolated struct MyAnimeListIDs: Sendable {
    var ofAniList: @Sendable (Int) async throws -> Int?
    /// AniList's ids by MyAnimeList's.
    var aniList: @Sendable ([Int]) async throws -> [Int: Int]

    /// The anime id list that skip segments and TMDB use too.
    static let list = MyAnimeListIDs(ofAniList: { try await AnimeIDMap.shared.myAnimeListID(aniList: $0) },
                                     aniList: { try await AnimeIDMap.shared.aniListIDs(myAnimeList: $0) })
}

nonisolated final class MyAnimeListService: ListService {
    let kind: ServerKind = .myAnimeList

    /// The user's entries by MyAnimeList's id.
    private struct Entries: Codable {
        var fetched: Date
        var byId: [Int: ALListEntry]
        /// MyAnimeList's ids of the anime AniList has without one, by AniList's.
        var linked: [Int: Int] = [:]
    }

    private struct Card: Codable {
        /// Without list state. Nil: AniList doesn't have the anime.
        var media: ALMedia?
        var fetched: Date
    }

    private struct State {
        /// Nil until the list was read, from MyAnimeList or from disk.
        var entries: Entries?
        /// Nil until read from disk.
        var cards: [Int: Card]?
        /// Entries changed or read on their own, newer than a list asked for before.
        var changes: [Int: (entry: ALListEntry?, at: Date)] = [:]
        /// Fetches the cards that are still missing.
        var filling: Task<Void, Never>?
    }

    private let client: MyAnimeListClient
    private let aniList: AniListClient
    private let ids: MyAnimeListIDs
    private let entriesFile: URL?
    private let cardsFile: URL?
    private let now: @Sendable () -> Date
    private let pause: Duration
    /// Told the lists as cards came in after they were asked for.
    private let filled: @Sendable ([ALListGroup]) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writer = DispatchQueue(label: "MyAnimeListService.writer", qos: .utility)

    /// - Parameters:
    ///   - pause: Between two requests for missing cards, so the pages keep most of AniList's limit.
    init(client: MyAnimeListClient, aniList: AniListClient, accountId: Int, ids: MyAnimeListIDs = .list, folder: URL?,
         pause: Duration = .seconds(5), now: @escaping @Sendable () -> Date = { Date() },
         filled: @escaping @Sendable ([ALListGroup]) -> Void) {
        self.client = client
        self.aniList = aniList
        self.ids = ids
        entriesFile = folder?.appendingPathComponent("entries-mal\(accountId).json")
        cardsFile = folder?.appendingPathComponent("cards-mal.json")
        self.pause = pause
        self.now = now
        self.filled = filled
    }

    func viewer() async throws -> ALViewer { try await client.viewer() }

    /// Signed out.
    func close() {
        client.close()
        stopFilling()
    }

    func forgetKept() {
        stopFilling()
        state.withLock { $0 = State() }
        // The files go with the catalog's folder, after the writes on their way.
        writer.sync {}
    }

    // MARK: - The lists

    @concurrent func lists(of viewerId: Int) async throws -> [ALListGroup] {
        let asked = now()
        let fresh = try await client.animeList()
        let linked = keptEntries()?.linked ?? [:]
        let entries = state.withLock { state in
            state.changes = state.changes.filter { $0.value.at > asked }
            var entries = Entries(fetched: asked, byId: fresh, linked: linked)
            for (id, change) in state.changes { entries.byId[id] = change.entry }
            state.entries = entries
            return entries
        }
        write(entries, to: entriesFile)
        readCards()
        for _ in 0..<Self.batchesAtOnce {
            let batch = wanted()
            guard !batch.isEmpty else { break }
            do {
                try await fetchCards(batch)
            } catch {
                // An older card does; without one, the lists kept before are more complete than these.
                guard state.withLock({ state in batch.allSatisfy { state.cards?[$0] != nil } }) else { throw error }
                break
            }
        }
        fillRest()
        let missing = state.withLock { state in entries.byId.keys.count { id in state.cards?[id].map { $0.media == nil } ?? false } }
        if missing > 0 { Log.network.notice("\(missing, privacy: .public) anime on the MyAnimeList list aren't on AniList and can't be shown") }
        return groups()
    }

    /// Cards fetched before the lists are shown: 200 anime, those being watched first.
    static let batchesAtOnce = 4
    private static let batchSize = 50

    /// The entries that have a card, by status.
    private func groups() -> [ALListGroup] {
        let (entries, cards) = state.withLock { ($0.entries?.byId ?? [:], $0.cards ?? [:]) }
        var media: [ALListStatus: [ALMedia]] = [:]
        for (id, entry) in entries {
            guard let status = entry.status, var card = cards[id]?.media else { continue }
            card.mediaListEntry = entry
            media[status, default: []].append(card)
        }
        return ALListStatus.allCases.compactMap { status in
            guard let own = media[status] else { return nil }
            let sorted = own.sorted { ($0.mediaListEntry?.updatedAt ?? 0, $0.id) > ($1.mediaListEntry?.updatedAt ?? 0, $1.id) }
            return ALListGroup(status: status, entries: sorted.map { .init(media: $0) })
        }
    }

    // MARK: - AniList's cards

    /// The next anime to ask AniList about: those without a card first, then those with an old one, and what is
    /// being watched before the rest.
    private func wanted() -> [Int] {
        let now = now()
        let order: [ALListStatus: Int] = [.current: 0, .repeating: 0, .paused: 1, .planning: 2, .completed: 3, .dropped: 4]
        return state.withLock { state in
            let cards = state.cards ?? [:]
            let stale = (state.entries?.byId ?? [:]).filter { id, _ in cards[id].map { !Self.isFresh($0, now: now) } ?? true }
            func rank(_ entry: (key: Int, value: ALListEntry)) -> (Int, Int, Int, Int) {
                (cards[entry.key] == nil ? 0 : 1, entry.value.status.flatMap { order[$0] } ?? 5, -(entry.value.updatedAt ?? 0), entry.key)
            }
            return stale.sorted { rank($0) < rank($1) }.prefix(Self.batchSize).map(\.key)
        }
    }

    private static func isFresh(_ card: Card, now: Date) -> Bool {
        let age = now.timeIntervalSince(card.fetched)
        guard let media = card.media else { return age < BocchiConstants.Cache.cardMissing }
        guard media.status != "FINISHED", media.status != "CANCELLED" else { return age < BocchiConstants.Cache.finishedCard }
        // The episode it was waiting for is out.
        if let airsAt = media.nextAiringEpisode?.airingAt, TimeInterval(airsAt) < now.timeIntervalSince1970 {
            return age < BocchiConstants.Cache.lists
        }
        return age < BocchiConstants.Cache.media
    }

    private func fetchCards(_ batch: [Int]) async throws {
        let asked = now()
        var found = Dictionary(try await aniList.cards(myAnimeList: batch).compactMap { media in media.idMal.map { ($0, media) } },
                               uniquingKeysWith: { a, _ in a })
        var linked: [Int: Int] = [:]
        let missing = batch.filter { found[$0] == nil }
        let pairs = missing.isEmpty ? [:] : try? await ids.aniList(missing)
        if let pairs, !pairs.isEmpty {
            let byAniList = Dictionary(pairs.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
            for var media in try await aniList.page(ALSearch(ids: pairs.values.sorted())).media {
                // One that AniList gives another MyAnimeList id is not this one, whatever the list says.
                guard media.idMal == nil, let id = byAniList[media.id] else { continue }
                media.idMal = id
                found[id] = media
                linked[media.id] = id
            }
        }
        // Without the pairs, a missing one may be on AniList after all: it is asked for again with the next lists.
        let missedAt = pairs == nil ? asked.addingTimeInterval(BocchiConstants.Cache.lists - BocchiConstants.Cache.cardMissing) : asked
        let (cards, entries) = state.withLock { state in
            for id in batch { state.cards?[id] = Card(media: found[id]?.card, fetched: found[id] == nil ? missedAt : asked) }
            if !linked.isEmpty { state.entries?.linked.merge(linked) { _, new in new } }
            return (state.cards, linked.isEmpty ? nil : state.entries)
        }
        if let cards { write(cards, to: cardsFile) }
        if let entries { write(entries, to: entriesFile) }
    }

    /// Gets the cards still missing, one request at a time. What fails is left for the next time the lists are
    /// asked for.
    private func fillRest() {
        guard !wanted().isEmpty else { return }
        state.withLock { state in
            guard state.filling == nil else { return }
            state.filling = Task(priority: .utility) {
                // Cancelled, another may already be in its place.
                defer { if !Task.isCancelled { self.state.withLock { $0.filling = nil } } }
                while !Task.isCancelled {
                    let batch = wanted()
                    guard !batch.isEmpty, (try? await Task.sleep(for: pause)) != nil, (try? await fetchCards(batch)) != nil,
                          !Task.isCancelled else { return }
                    filled(groups())
                }
            }
        }
    }

    private func stopFilling() {
        state.withLock { state in
            state.filling?.cancel()
            state.filling = nil
        }
    }

    // MARK: - Entries

    func listed(_ media: [ALMedia], asked: Date) -> (media: [ALMedia], asOf: Date) {
        // Not known yet: nothing newer about the entries is to give way to this.
        guard let entries = keptEntries() else { return (media, .distantPast) }
        let listed = media.map { media in
            var media = media
            media.mediaListEntry = (media.idMal ?? entries.linked[media.id]).flatMap { entries.byId[$0] }
            return media
        }
        renewCards(from: listed, asked: asked)
        return (listed, entries.fetched)
    }

    /// AniList has said something newer about these: when their next episode comes out, for one.
    private func renewCards(from answer: [ALMedia], asked: Date) {
        state.withLock { state in
            for media in answer {
                guard let id = media.idMal, let card = state.cards?[id], card.fetched < asked else { continue }
                state.cards?[id] = Card(media: media.card, fetched: asked)
            }
        }
    }

    func entry(of media: ALMedia) async throws -> ALListEntry? {
        let id = try await animeId(of: media)
        let asked = now()
        let entry = try await client.entry(animeId: id)
        note(entry, id, asOf: asked)
        return entry
    }

    func save(_ change: AniListClient.EntryChange, to media: ALMedia) async throws -> ALListEntry {
        let id = try await animeId(of: media)
        let entry = try await client.save(change, animeId: id, before: media.mediaListEntry)
        note(entry, id, asOf: now())
        return entry
    }

    func remove(_ entry: ALListEntry, of media: ALMedia) async throws {
        let id = try await animeId(of: media)
        try await client.delete(animeId: id)
        note(nil, id, asOf: now())
    }

    /// An entry as it was at `asOf`, unless something newer is known: an answer can take longer than a change made
    /// after it was asked for.
    private func note(_ entry: ALListEntry?, _ id: Int, asOf: Date) {
        _ = keptEntries()
        let entries: Entries? = state.withLock { state in
            guard max(state.changes[id]?.at ?? .distantPast, state.entries?.fetched ?? .distantPast) <= asOf else { return nil }
            state.changes[id] = (entry, asOf)
            state.entries?.byId[id] = entry
            return state.entries
        }
        if let entries { write(entries, to: entriesFile) }
    }

    /// What the anime is on MyAnimeList. Never a guess: the user's list would say something about another anime.
    private func animeId(of media: ALMedia) async throws -> Int {
        if let id = media.idMal ?? keptEntries()?.linked[media.id] { return id }
        let paired: Int?
        do {
            paired = try await ids.ofAniList(media.id)
        } catch {
            // Not a refusal: a watched episode waits until it can be found out.
            throw MyAnimeListError.unreachable
        }
        guard let id = paired else { throw ListChangeRefused.notOnMyAnimeList }
        // AniList may have the MyAnimeList entry under another of its own.
        guard try await aniList.cards(myAnimeList: [id]).isEmpty else { throw ListChangeRefused.notOnMyAnimeList }
        let entries = state.withLock { state in
            state.entries?.linked[media.id] = id
            return state.entries
        }
        if let entries { write(entries, to: entriesFile) }
        return id
    }

    // MARK: - On disk

    private func keptEntries() -> Entries? {
        if let entries = state.withLock({ $0.entries }) { return entries }
        guard let read: Entries = read(entriesFile) else { return nil }
        return state.withLock { state in
            if state.entries == nil { state.entries = read }
            return state.entries
        }
    }

    private func readCards() {
        guard state.withLock({ $0.cards == nil }) else { return }
        let read: [Int: Card] = read(cardsFile) ?? [:]
        state.withLock { state in if state.cards == nil { state.cards = read } }
    }

    private func read<T: Decodable>(_ file: URL?) -> T? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write<T: Encodable & Sendable>(_ value: T, to file: URL?) {
        guard let file else { return }
        writer.async {
            if let data = try? JSONEncoder().encode(value) { try? data.write(to: file, options: .atomic) }
        }
    }
}

private nonisolated extension ALMedia {
    /// What a list has of an anime: without what only its page asks for, and the user's entry.
    var card: ALMedia {
        var card = self
        card.mediaListEntry = nil
        card.tags = nil
        card.trailer = nil
        card.streamingEpisodes = nil
        card.externalLinks = nil
        card.airingSchedule = nil
        card.relations = nil
        card.studios = nil
        card.recommendations = nil
        return card
    }
}
