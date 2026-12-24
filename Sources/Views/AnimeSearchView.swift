//
//  AnimeSearchView.swift
//  BocchiPlayer
//
//  Search with Shiru's filters: genres, season and year, format, status and sort. More pages load
//  while scrolling.
//

import SwiftUI
import KitaCore

struct AnimeSearchView: View {
    @ObservedObject private var navigation = BocchiNavigation.shared
    @StateObject private var model = AnimeSearchModel()
    @Environment(\.isPageCovered) private var isCovered
    @State private var isShowingFilters = false

    var body: some View {
        QuietScrollView {
            VStack(alignment: .leading, spacing: 20) {
                let chips = navigation.searchFilters.chips
                if !chips.isEmpty {
                    FilterChipRow(chips: chips) { navigation.searchFilters.remove($0) }
                        onClear: { navigation.searchFilters = navigation.searchFilters.cleared }
                }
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
        .pageSearch(text: $navigation.searchText, prompt: "Search anime")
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
            Section("Genres") { GenreToggles(genres: $filters.genres) }
        }
        .filterFormStyle()
    }
}
