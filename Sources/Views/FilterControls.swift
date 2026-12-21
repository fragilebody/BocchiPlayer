//
//  FilterControls.swift
//  BocchiPlayer
//
//  What the Filter buttons of Search and the Watchlist share: the chips above the results, and the
//  genre buttons and look of the popover's form.
//

import SwiftUI
import KitaCore

/// One filter in use, as shown above the results.
nonisolated struct FilterChip: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
}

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
                .buttonStyle(.link)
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
        .buttonBorderShape(.capsule)
    }
}

extension View {
    /// A form that fits its popover without scrolling.
    func filterFormStyle() -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 340)
    }
}
