//
//  FilterControls.swift
//  BocchiPlayer
//
//  What the Filter buttons of Search and the Watchlist share: the chips above the results, and the
//  genre buttons and look of the popover's form.
//

import SwiftUI
import KitaCore

/// The filters in use; a click takes one away.
struct FilterChipRow: View {
    let chips: [FilterChip]
    let onRemove: (FilterChip) -> Void
    let onClear: () -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(chips) { chip in
                Button { onRemove(chip) } label: {
                    HStack(spacing: 4) {
                        Text(chip.label)
                        Image(systemName: "xmark").imageScale(.small).foregroundStyle(.secondary)
                    }
                }
                .buttonBorderShape(.capsule)
                .accessibilityLabel("Remove \(chip.label)")
                .help("Remove this filter")
            }
            Button("Clear All", action: onClear)
                #if os(macOS)
                .buttonStyle(.link)
                #else
                .buttonStyle(.borderless)
                #endif
                .padding(.vertical, 3)
        }
    }
}

/// AniList's genres, each a button that stays pressed. An anime must have every one picked.
struct GenreToggles: View {
    @Binding var genres: [String]

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(SearchFilters.allGenres, id: \.self) { genre in
                Toggle(genre, isOn: Binding(
                    get: { genres.contains(genre) },
                    set: { on in
                        if on { genres.append(genre) } else { genres.removeAll { $0 == genre } }
                    }))
            }
        }
        .toggleStyle(.button)
        #if os(iOS)
        // Without it they look like text until they are on.
        .buttonStyle(.bordered)
        #endif
        .buttonBorderShape(.capsule)
    }
}

extension View {
    /// On the Mac a form that fits its popover without scrolling.
    func filterFormStyle() -> some View {
        #if os(macOS)
        formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 340)
        #else
        formStyle(.grouped)
        #endif
    }
}

/// How a list is narrowed down: the Filter button's popover on the Mac, a sheet on iOS.
struct WatchlistFilterForm: View {
    @Binding var filters: WatchlistFilters
    let years: [Int]

    var body: some View {
        Form {
            Section {
                picker("Format", $filters.format, WatchlistFilters.formats)
                picker("Airing Status", $filters.status, WatchlistFilters.statuses)
                picker("Country", $filters.country, WatchlistFilters.countries)
                Picker("Year", selection: $filters.year) {
                    Text("Any").tag(Int?.none)
                    ForEach(years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                }
            }
            Section("Genres") { GenreToggles(genres: $filters.genres) }
        }
        .filterFormStyle()
    }

    private func picker(_ title: String, _ selection: Binding<String?>, _ choices: [(String, String)]) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag(String?.none)
            ForEach(choices, id: \.0) { Text($0.1).tag(String?.some($0.0)) }
        }
    }
}

/// How a search is narrowed down.
struct SearchFilterForm: View {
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
