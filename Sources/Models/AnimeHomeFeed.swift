//
//  AnimeHomeFeed.swift
//  BocchiPlayer
//
//  What Home's rows and banner hold. Each row shows what was kept from last time at once and replaces it
//  when AniList answers.
//

import Foundation
import Combine
import os
import KitaCore
#if os(iOS)
import UIKit
#endif

nonisolated enum AnimeSeason {
    static let names = ["WINTER", "SPRING", "SUMMER", "FALL"]

    static func current(_ date: Date = Date()) -> (season: String, year: Int) {
        let c = Calendar.current.dateComponents([.month, .year], from: date)
        return (names[((c.month ?? 1) - 1) / 3], c.year ?? 2026)
    }

    static func next(_ date: Date = Date()) -> (season: String, year: Int) {
        let now = current(date)
        let index = names.firstIndex(of: now.season)!
        return index == 3 ? (names[0], now.year + 1) : (names[index + 1], now.year)
    }

    static func label(_ season: String) -> String { season.prefix(1) + season.dropFirst().lowercased() }
}

@MainActor
final class AnimeHomeFeed: ObservableObject {
    /// One feed for the app's life, so going back to Home shows it as it was.
    static let shared = AnimeHomeFeed()

    @Published var continueWatching: [MediaItem] = []
    @Published var nextUp: [MediaItem] = []
    @Published var rows: [HomeSection: [ALMedia]] = [:]
    @Published var banner: [ALMedia] = []
    @Published var isLoading = false
    @Published var failed = false

    private let catalog = AnimeCatalog.shared
    static let listRowLimit = 30

    func search(for section: HomeSection) -> ALSearch? {
        var s: ALSearch
        switch section {
        case .trending: s = ALSearch(sort: ["TRENDING_DESC", "POPULARITY_DESC"])
        case .airingNow: s = ALSearch(sort: ["POPULARITY_DESC"], statuses: ["RELEASING"])
        case .thisSeason:
            let now = AnimeSeason.current()
            s = ALSearch(sort: ["POPULARITY_DESC"], season: now.season, seasonYear: now.year)
        case .nextSeason:
            let next = AnimeSeason.next()
            s = ALSearch(sort: ["POPULARITY_DESC"], season: next.season, seasonYear: next.year)
        case .popular: s = ALSearch(sort: ["POPULARITY_DESC"])
        default: return nil
        }
        if !BocchiSettings.showAdult { s.isAdult = false }
        return s
    }

    /// Rows from what was kept at once, then AniList for the rows whose kept answer is too old
    /// (`.fresh`), or for every row (`.refresh`). What was kept (rows, banner, Continue Watching and
    /// Next Up as they were last time) is in place before anything is asked, so the page doesn't
    /// shift as answers come in.
    func reload(server: (any MediaServer)?, sections: [HomeSection], policy: CachePolicy = .fresh) async {
        isLoading = true
        failed = false
        defer { isLoading = false }
        for section in sections {
            if let s = search(for: section), rows[section] == nil, let kept = catalog.cachedSearch(s, perPage: 25) {
                rows[section] = kept
            }
        }
        if let lists = catalog.cachedLists() { applyLists(lists) }
        updateBanner()
        if let caching = server as? CachingMediaServer {
            if continueWatching.isEmpty, let kept = await caching.cachedContinueWatching(limit: AppConstants.API.resumeLimit) {
                continueWatching = kept
            }
            if nextUp.isEmpty, let kept = await caching.cachedNextUp(limit: AppConstants.API.nextUpLimit) { nextUp = kept }
        }

        // Started together, awaited in turn: not a task group, which an optimized build let end
        // before its main-actor children did (see `SourceSearch`).
        var work = episodeRowWork(server: server)
        if catalog.isSignedIn {
            work.append(Task { @MainActor in
                if let lists = try? await self.catalog.lists(policy: policy) { self.applyLists(lists) }
            })
        }
        for section in sections {
            guard let s = search(for: section) else { continue }
            work.append(Task { @MainActor in
                do {
                    self.rows[section] = try await self.catalog.search(s, perPage: 25, policy: policy).media
                } catch {
                    if self.rows[section] == nil { self.failed = true }
                }
                if section == .trending { self.updateBanner() }
            })
        }
        for task in work { await task.value }
        prefetchBannerBackdrops()
    }

    /// Continue Watching and Next Up again, without the other rows: after an anime's page (which
    /// fetched its episodes' titles and pictures) or once late episode data came in. Cheap: the
    /// lists and episode data come from what is kept.
    func reloadEpisodeRows(server: (any MediaServer)?) async {
        for task in episodeRowWork(server: server) { await task.value }
    }

    private func episodeRowWork(server: (any MediaServer)?) -> [Task<Void, Never>] {
        guard let server else { return [] }
        // By content: the same episodes come again with their pictures and names, or further along.
        return [
            Task { @MainActor in
                if let items = try? await server.continueWatching(limit: AppConstants.API.resumeLimit),
                   !items.hasSameContent(as: self.continueWatching) { self.continueWatching = items }
            },
            Task { @MainActor in
                if let items = try? await server.nextUp(limit: AppConstants.API.nextUpLimit),
                   !items.hasSameContent(as: self.nextUp) { self.nextUp = items }
            },
        ]
    }

    /// The banner's anime: the trending row's with a banner picture. Left alone while they're the same.
    private func updateBanner() {
        let media = Array((rows[.trending] ?? []).filter { $0.bannerImage != nil }.prefix(8))
        if media != banner { banner = media }
    }

    /// TMDB's series for each banner anime, so its backdrop is there when the banner turns to it.
    private func prefetchBannerBackdrops() {
        #if os(iOS)
        for media in banner {
            Task(priority: .utility) {
                // An iPad's banner is mostly wide.
                guard let url = await TallPictures.shared.address(for: media, waitingAtMost: .seconds(20)),
                      UIDevice.current.userInterfaceIdiom == .phone, let picture = AnimeArtwork.tall(url, of: media.id) else { return }
                _ = await ImageStore.shared.image(for: picture, keepingInMemory: false)
            }
        }
        #endif
        guard TMDBClient.shared.isEnabled else { return }
        for media in banner {
            Task.detached(priority: .utility) {
                _ = await TMDBMetadata.details(for: media, mappings: AniZipClient.shared.kept(anilistId: media.id)?.mappings,
                                               includesEpisodes: false)
            }
        }
    }

    /// The lists and cards as kept now (after a change the user made), without asking AniList.
    func applyKeptLists() {
        if let lists = catalog.cachedLists() { applyLists(lists) }
        for (section, items) in rows {
            var updated = items
            var changed = false
            for index in updated.indices {
                if let fresh = catalog.inMemory(updated[index].id), fresh != updated[index] {
                    updated[index] = fresh
                    changed = true
                }
            }
            if changed { rows[section] = updated }
        }
    }

    private func applyLists(_ lists: [ALListStatus: [ALMedia]]) {
        // A row is a glance; Show All opens the whole list.
        rows[.watching] = Array(((lists[.current] ?? []) + (lists[.repeating] ?? [])).prefix(Self.listRowLimit))
        rows[.planning] = Array((lists[.planning] ?? []).prefix(Self.listRowLimit))
        rows[.recentlyCompleted] = Array((lists[.completed] ?? []).prefix(Self.listRowLimit))
    }
}

/// Which picture each banner anime showed last (TMDB's backdrop or AniList's banner), so a launch
/// shows it from disk at once instead of after TMDB is asked again which backdrop it has. Cleared
/// with the rest of the cache (`BocchiCache.clear`).
nonisolated enum HomeBannerPictures {
    private struct Entry: Codable {
        var id: Int
        var url: String
        /// One of `TallPictures`; nil for a wide one.
        var isTall: Bool?
    }

    /// Most recent last.
    private static let entries = OSAllocatedUnfairLock<[Entry]?>(initialState: nil)
    private static let limit = 50

    static var file: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("HomeBanner.json")
    }

    /// - Parameter isTall: Which shape is meant. Both are remembered, as an iPad shows either.
    static func url(for id: Int, isTall: Bool = false) -> String? {
        entries.withLock { state in
            if state == nil { state = read() }
            return state?.last { $0.id == id && ($0.isTall == true) == isTall }?.url
        }
    }

    /// What the banner tries to show, one after the other: the season's own or TMDB's backdrop where there is one
    /// (the feed fetched it ahead), else AniList's banner. Those not as good as `showing`, which is there already,
    /// are left out, so a remembered picture stays when they don't answer in time.
    static func choices(for media: ALMedia, pixelWidth: Int, showing: String?) async -> [String] {
        let found = await TMDBMetadata.backdrops(for: media, pixelWidth: pixelWidth)
        guard let showing else { return found + [media.bannerImage].compactMap { $0 } }
        return Array(found.prefix { $0 != showing })
    }

    static func remember(_ url: String, for id: Int, isTall: Bool = false) {
        let changed: [Entry]? = entries.withLock { state in
            var list = state ?? read()
            let isSame = { (entry: Entry) in entry.id == id && (entry.isTall == true) == isTall }
            if list.last(where: isSame)?.url == url {
                state = list
                return nil
            }
            list.removeAll(where: isSame)
            list.append(Entry(id: id, url: url, isTall: isTall ? true : nil))
            list = Array(list.suffix(limit))
            state = list
            return list
        }
        if let changed, let file, let data = try? JSONEncoder().encode(changed) { try? data.write(to: file, options: .atomic) }
    }

    static func forget() {
        entries.withLock { $0 = [] }
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private static func read() -> [Entry] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
}
