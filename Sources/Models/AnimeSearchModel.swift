//
//  AnimeSearchModel.swift
//  BocchiPlayer
//
//  What Search asks AniList for (Shiru's filters: genres, season and year, format, status and sort), and
//  its answer, page by page.
//

import Foundation
import Combine
import KitaCore

/// One filter in use, as shown above the results.
nonisolated struct FilterChip: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
}

nonisolated struct SearchFilters: Equatable, Hashable {
    var genres: [String] = []
    var season: String?
    var year: Int?
    var format: String?
    var status: String?
    var sort: String = "POPULARITY_DESC"
    var onListOnly = false

    static let allGenres = ["Action", "Adventure", "Comedy", "Drama", "Ecchi", "Fantasy", "Horror", "Mahou Shoujo",
                            "Mecha", "Music", "Mystery", "Psychological", "Romance", "Sci-Fi", "Slice of Life",
                            "Sports", "Supernatural", "Thriller"]
    static let formats: [(String, String)] = [("TV", "TV"), ("TV_SHORT", "TV Short"), ("MOVIE", "Movie"),
                                              ("SPECIAL", "Special"), ("OVA", "OVA"), ("ONA", "ONA")]
    static let statuses: [(String, String)] = [("RELEASING", "Airing"), ("FINISHED", "Finished"),
                                               ("NOT_YET_RELEASED", "Upcoming"), ("HIATUS", "Hiatus")]
    static let sorts: [(String, String)] = [("POPULARITY_DESC", "Popularity"), ("TRENDING_DESC", "Trending"),
                                            ("SCORE_DESC", "Score"), ("START_DATE_DESC", "Newest"),
                                            ("FAVOURITES_DESC", "Favourites"), ("TITLE_ROMAJI", "Title")]

    /// The filters in use, without the sort order (it has its own menu and always has a value).
    var chips: [FilterChip] {
        var out = genres.map { FilterChip(id: "genre:\($0)", label: $0) }
        if let season { out.append(FilterChip(id: "season", label: AnimeSeason.label(season))) }
        if let year { out.append(FilterChip(id: "year", label: String(year))) }
        if let format { out.append(FilterChip(id: "format", label: Self.formats.first { $0.0 == format }?.1 ?? format)) }
        if let status { out.append(FilterChip(id: "status", label: Self.statuses.first { $0.0 == status }?.1 ?? status)) }
        if onListOnly { out.append(FilterChip(id: "onList", label: "On My Lists")) }
        return out
    }

    mutating func remove(_ chip: FilterChip) {
        switch chip.id {
        case "season": season = nil
        case "year": year = nil
        case "format": format = nil
        case "status": status = nil
        case "onList": onListOnly = false
        default: genres.removeAll { chip.id == "genre:\($0)" }
        }
    }

    /// Without its filters, in the same order.
    var cleared: SearchFilters { SearchFilters(sort: sort) }

    func search(text: String) -> ALSearch {
        var s = ALSearch()
        s.search = text.isEmpty ? nil : text
        s.sort = text.isEmpty ? [sort] : ["SEARCH_MATCH", sort]
        s.genres = genres.isEmpty ? nil : genres
        s.season = season
        s.seasonYear = year
        s.formats = format.map { [$0] }
        s.statuses = status.map { [$0] }
        s.onList = onListOnly ? true : nil
        if !BocchiSettings.showAdult { s.isAdult = false }
        return s
    }
}

@MainActor
final class AnimeSearchModel: ObservableObject {
    @Published private(set) var results: [ALMedia] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    private var page = 1
    private var hasMore = true
    private var current: ALSearch?
    /// What `results` are of, and for which account: they carry its list entries.
    private var answered: (search: ALSearch, viewer: String?)?
    /// The end was reached while an answer was still on its way.
    private var wantsMore = false
    private let catalog: AnimeCatalog

    init(catalog: AnimeCatalog? = nil) {
        self.catalog = catalog ?? .shared
    }

    /// Whether `results` are what `search` finds now: a page come back to keeps them, and its place.
    /// Not while another is on its way, which would take their place.
    func shows(_ search: ALSearch) -> Bool {
        guard let answered, answered.search == search, current == search, error == nil, !results.isEmpty else { return false }
        return answered.viewer == catalog.viewer?.account && catalog.hasFreshSearch(search)
    }

    func run(_ search: ALSearch) async {
        current = search
        page = 1
        hasMore = true
        error = nil
        if let kept = catalog.cachedSearch(search, page: 1) { (results, answered) = (kept, (search, catalog.viewer?.account)) }
        await load(reset: true)
    }

    func loadMore() {
        guard hasMore else { return }
        // The grid asks once.
        guard !isLoading else { return wantsMore = true }
        Task { await load(reset: false) }
    }

    /// - Parameter mediaId: nil when any may have changed.
    func refreshEntry(mediaId: Int?) {
        guard let mediaId else {
            let fresh = catalog.withEntries(results)
            if fresh.map(\.mediaListEntry) != results.map(\.mediaListEntry) { results = fresh }
            return
        }
        guard let fresh = catalog.inMemory(mediaId),
              let index = results.firstIndex(where: { $0.id == mediaId }),
              results[index] != fresh else { return }
        results[index] = fresh
    }

    private func load(reset: Bool) async {
        guard let search = current else { return }
        let viewer = catalog.viewer?.account
        wantsMore = false
        isLoading = true
        defer { isLoading = false }
        do {
            let answer = try await catalog.search(search, page: page)
            guard search == current else { return }
            if reset {
                (results, answered) = (answer.media, (search, viewer))
            } else {
                let seen = Set(results.map(\.id))
                results += answer.media.filter { !seen.contains($0.id) }
            }
            hasMore = answer.hasNextPage
            page += 1
            if wantsMore, hasMore { await load(reset: false) }
        } catch is CancellationError {
        } catch {
            guard search == current else { return }
            self.error = error.localizedDescription
        }
    }
}
