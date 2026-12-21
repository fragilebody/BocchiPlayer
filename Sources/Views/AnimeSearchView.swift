//
//  AnimeSearchView.swift
//  BocchiPlayer
//
//  Search with Shiru's filters: genres, season and year, format, status and sort. More pages load
//  while scrolling.
//

import SwiftUI
import Combine
import KitaCore

struct SearchFilters: Equatable, Hashable {
    var genres: [String] = []
    var season: String?
    var year: Int?
    var format: String?
    var status: String?
    var sort: String = "POPULARITY_DESC"
    var onListOnly = false

    var isEmpty: Bool { self == SearchFilters() }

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

    func run(_ search: ALSearch) async {
        current = search
        page = 1
        hasMore = true
        error = nil
        if let kept = AnimeCatalog.shared.cachedSearch(search, page: 1) { results = kept }
        await load(reset: true)
    }

    func loadMore() {
        guard hasMore, !isLoading else { return }
        Task { await load(reset: false) }
    }

    func refreshEntry(mediaId: Int) {
        guard let fresh = AnimeCatalog.shared.cached(mediaId),
              let index = results.firstIndex(where: { $0.id == mediaId }),
              results[index] != fresh else { return }
        results[index] = fresh
    }

    private func load(reset: Bool) async {
        guard let search = current else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let answer = try await AnimeCatalog.shared.search(search, page: page)
            guard search == current else { return }
            if reset {
                results = answer.media
            } else {
                let seen = Set(results.map(\.id))
                results += answer.media.filter { !seen.contains($0.id) }
            }
            hasMore = answer.hasNextPage
            page += 1
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct AnimeSearchView: View {
    @ObservedObject private var navigation = BocchiNavigation.shared
    @StateObject private var model = AnimeSearchModel()
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        QuietScrollView {
            VStack(alignment: .leading, spacing: 20) {
                filterBar
                if model.results.isEmpty, model.isLoading {
                    DelayedLoadingIndicator().controlSize(.large).frame(maxWidth: .infinity, minHeight: 300)
                } else if model.results.isEmpty, let error = model.error {
                    ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(error))
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if model.results.isEmpty {
                    ContentUnavailableView.search(text: navigation.searchText)
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    AnimeGrid(media: model.results) { model.loadMore() }
                }
            }
            .padding(AppConstants.Layout.contentPadding)
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .searchable(text: $navigation.searchText, placement: .toolbar, prompt: "Search anime")
        .searchFocused($isSearchFocused)
        .takesFindFocus($isSearchFocused)
        .navigationTitle("Search")
        .task(id: SearchKey(text: navigation.searchText, filters: navigation.searchFilters)) {
            // Typing settles before asking.
            if !navigation.searchText.isEmpty { try? await Task.sleep(for: AppConstants.API.searchDebounce) }
            guard !Task.isCancelled else { return }
            await model.run(navigation.searchFilters.search(text: navigation.searchText))
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged)) { note in
            if let mediaId = note.object as? Int { model.refreshEntry(mediaId: mediaId) }
        }
    }

    private struct SearchKey: Equatable { var text: String; var filters: SearchFilters }

    private var filterBar: some View {
        let filters = $navigation.searchFilters
        return HStack(spacing: 10) {
            Menu {
                ForEach(SearchFilters.allGenres, id: \.self) { genre in
                    Toggle(genre, isOn: Binding(
                        get: { filters.wrappedValue.genres.contains(genre) },
                        set: { on in
                            if on { filters.wrappedValue.genres.append(genre) }
                            else { filters.wrappedValue.genres.removeAll { $0 == genre } }
                        }))
                }
            } label: {
                Text(filters.wrappedValue.genres.isEmpty ? "Genres" : filters.wrappedValue.genres.joined(separator: ", "))
            }
            .fixedSize()

            Picker("Season", selection: filters.season) {
                Text("Any Season").tag(String?.none)
                ForEach(AnimeSeason.names, id: \.self) { Text(AnimeSeason.label($0)).tag(String?.some($0)) }
            }
            .fixedSize()

            Picker("Year", selection: filters.year) {
                Text("Any Year").tag(Int?.none)
                ForEach((1970...(AnimeSeason.current().year + 1)).reversed(), id: \.self) { Text(String($0)).tag(Int?.some($0)) }
            }
            .fixedSize()

            Picker("Format", selection: filters.format) {
                Text("Any Format").tag(String?.none)
                ForEach(SearchFilters.formats, id: \.0) { Text($0.1).tag(String?.some($0.0)) }
            }
            .fixedSize()

            Picker("Status", selection: filters.status) {
                Text("Any Status").tag(String?.none)
                ForEach(SearchFilters.statuses, id: \.0) { Text($0.1).tag(String?.some($0.0)) }
            }
            .fixedSize()

            Picker("Sort", selection: filters.sort) {
                ForEach(SearchFilters.sorts, id: \.0) { Text($0.1).tag($0.0) }
            }
            .fixedSize()

            Spacer()
            if !navigation.searchFilters.isEmpty {
                Button("Clear") { navigation.searchFilters = SearchFilters() }
            }
        }
        .labelsHidden()
        .controlSize(.regular)
    }
}
