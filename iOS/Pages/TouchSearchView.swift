//
//  TouchSearchView.swift
//  BocchiPlayer (iOS)
//
//  All of AniList: by title, and by season, format, status and genre.
//

import SwiftUI
import KitaCore

struct TouchSearchView: View {
    @ObservedObject private var navigation = BocchiNavigation.shared
    @StateObject private var model = AnimeSearchModel()
    @State private var isShowingFilters = false
    @State private var position = ScrollPosition()

    private struct SearchKey: Equatable { var text: String; var filters: SearchFilters }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let chips = navigation.searchFilters.chips
                if !chips.isEmpty {
                    FilterChipRow(chips: chips) { navigation.searchFilters.remove($0) }
                        onClear: { navigation.searchFilters = navigation.searchFilters.cleared }
                        .padding(.horizontal, TouchLayout.margin)
                }
                TouchPosterGrid(media: model.results, onReachEnd: model.loadMore)
            }
            .padding(.vertical, 8)
        }
        .overlay {
            if model.results.isEmpty {
                if model.isLoading {
                    DelayedLoadingIndicator()
                } else if let error = model.error {
                    ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    ContentUnavailableView.search(text: navigation.searchText)
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        // What is found is shown from its start.
        .scrollPosition($position)
        .onChange(of: navigation.searchText) { position.scrollTo(edge: .top) }
        .scrollAwayBar { BarSearchField(prompt: "Search anime", text: $navigation.searchText) }
        .navigationTitle("Search")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Filter", systemImage: "line.3.horizontal.decrease") { isShowingFilters = true }
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort By", selection: $navigation.searchFilters.sort) {
                        ForEach(SearchFilters.sorts, id: \.0) { Text($0.1).tag($0.0) }
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingFilters) { FilterSheet { SearchFilterForm(filters: $navigation.searchFilters) } }
        .task(id: SearchKey(text: navigation.searchText, filters: navigation.searchFilters)) {
            guard !model.shows(navigation.searchFilters.search(text: navigation.searchText)) else { return }
            // Typing settles before asking.
            if !navigation.searchText.isEmpty { try? await Task.sleep(for: AppConstants.API.searchDebounce) }
            guard !Task.isCancelled else { return }
            await model.run(navigation.searchFilters.search(text: navigation.searchText))
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged)) { note in
            if let mediaId = note.object as? Int { model.refreshEntry(mediaId: mediaId) }
        }
    }
}
