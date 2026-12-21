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

    /// One filter in use, as shown above the results.
    struct Chip: Identifiable, Equatable {
        var id: String
        var label: String
    }

    /// The filters in use, without the sort order (it has its own menu and always has a value).
    var chips: [Chip] {
        var out = genres.map { Chip(id: "genre:\($0)", label: $0) }
        if let season { out.append(Chip(id: "season", label: AnimeSeason.label(season))) }
        if let year { out.append(Chip(id: "year", label: String(year))) }
        if let format { out.append(Chip(id: "format", label: Self.formats.first { $0.0 == format }?.1 ?? format)) }
        if let status { out.append(Chip(id: "status", label: Self.statuses.first { $0.0 == status }?.1 ?? status)) }
        if onListOnly { out.append(Chip(id: "onList", label: "On My Lists")) }
        return out
    }

    mutating func remove(_ chip: Chip) {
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
    @Environment(\.isPageCovered) private var isCovered
    @State private var isShowingFilters = false

    var body: some View {
        QuietScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !navigation.searchFilters.chips.isEmpty { chipRow }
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
        .toolbar { if !isCovered { toolbar } }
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

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { isShowingFilters.toggle() } label: { Label("Filter", systemImage: "line.3.horizontal.decrease") }
                .help("Filter")
                .popover(isPresented: $isShowingFilters, arrowEdge: .bottom) {
                    SearchFilterForm(filters: $navigation.searchFilters)
                }
            Menu {
                Picker("Sort By", selection: $navigation.searchFilters.sort) {
                    ForEach(SearchFilters.sorts, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort")
        }
    }

    /// The filters in use; a click takes one away.
    private var chipRow: some View {
        FlowLayout(spacing: 8) {
            ForEach(navigation.searchFilters.chips) { chip in
                Button { navigation.searchFilters.remove(chip) } label: {
                    HStack(spacing: 4) {
                        Text(chip.label)
                        Image(systemName: "xmark").imageScale(.small).foregroundStyle(.secondary)
                    }
                }
                .buttonBorderShape(.capsule)
                .accessibilityLabel("Remove \(chip.label)")
                .help("Remove this filter")
            }
            Button("Clear All") { navigation.searchFilters = navigation.searchFilters.cleared }
                .buttonStyle(.link)
                .padding(.vertical, 3)
        }
    }
}

/// The Filter button's popover.
private struct SearchFilterForm: View {
    @Binding var filters: SearchFilters
    @Environment(\.isBrowsingAsGuest) private var isGuest

    var body: some View {
        Form {
            Section {
                Picker("Season", selection: $filters.season) {
                    Text("Any").tag(String?.none)
                    ForEach(AnimeSeason.names, id: \.self) { Text(AnimeSeason.label($0)).tag(String?.some($0)) }
                }
                Picker("Year", selection: $filters.year) {
                    Text("Any").tag(Int?.none)
                    ForEach((1970...(AnimeSeason.current().year + 1)).reversed(), id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                }
                Picker("Format", selection: $filters.format) {
                    Text("Any").tag(String?.none)
                    ForEach(SearchFilters.formats, id: \.0) { Text($0.1).tag(String?.some($0.0)) }
                }
                Picker("Status", selection: $filters.status) {
                    Text("Any").tag(String?.none)
                    ForEach(SearchFilters.statuses, id: \.0) { Text($0.1).tag(String?.some($0.0)) }
                }
                if !isGuest { Toggle("On My Lists", isOn: $filters.onListOnly) }
            }
            Section("Genres") {
                FlowLayout(spacing: 6) {
                    ForEach(SearchFilters.allGenres, id: \.self) { genre in
                        Toggle(genre, isOn: Binding(
                            get: { filters.genres.contains(genre) },
                            set: { on in
                                if on { filters.genres.append(genre) } else { filters.genres.removeAll { $0 == genre } }
                            }))
                    }
                }
                .toggleStyle(.button)
                .buttonBorderShape(.capsule)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 340)
    }
}
