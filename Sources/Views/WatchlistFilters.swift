//
//  WatchlistFilters.swift
//  BocchiPlayer
//
//  How a Watchlist page is sorted and narrowed down: the choices of AniList's own list page, worked
//  out on the lists already here. The page's Filter form is here too.
//

import SwiftUI
import KitaCore

/// The order of the Watchlist pages. Saved as "score-desc".
nonisolated struct WatchlistSort: Equatable, Hashable, Sendable, RawRepresentable {
    enum Key: String, CaseIterable, Identifiable, Sendable {
        case title, score, progress, updated, added, started, completed, released, averageScore, popularity

        var id: String { rawValue }

        var label: String {
            switch self {
            case .title: return "Title"
            case .score: return "Score"
            case .progress: return "Progress"
            case .updated: return "Last Updated"
            case .added: return "Last Added"
            case .started: return "Start Date"
            case .completed: return "Completed Date"
            case .released: return "Release Date"
            case .averageScore: return "Average Score"
            case .popularity: return "Popularity"
            }
        }
    }

    /// Choosing another key starts it the way it is usually wanted: titles from A, the rest from the top.
    var key: Key { didSet { if key != oldValue { isAscending = key == .title } } }
    var isAscending: Bool

    static let `default` = WatchlistSort(key: .updated, isAscending: false)

    init(key: Key, isAscending: Bool) {
        self.key = key
        self.isAscending = isAscending
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "-")
        guard parts.count == 2, let key = Key(rawValue: String(parts[0])) else { return nil }
        self.init(key: key, isAscending: parts[1] == "asc")
    }

    var rawValue: String { "\(key.rawValue)-\(isAscending ? "asc" : "desc")" }

    /// Entries without a value (not rated, no date) come last in either direction, and equal ones
    /// go by title.
    func sorted(_ media: [ALMedia], language: TitleLanguage) -> [ALMedia] {
        let keyed = media.map { (media: $0, title: $0.title.display(language), value: value(of: $0)) }
        return keyed.sorted { a, b in
            if key != .title {
                switch (a.value, b.value) {
                case (let x?, let y?) where x != y: return isAscending ? x < y : x > y
                case (.some, nil): return true
                case (nil, .some): return false
                default: break
                }
            }
            let order = a.title.localizedStandardCompare(b.title)
            if order == .orderedSame { return a.media.id < b.media.id }
            return key == .title && !isAscending ? order == .orderedDescending : order == .orderedAscending
        }
        .map(\.media)
    }

    private func value(of media: ALMedia) -> Double? {
        let entry = media.mediaListEntry
        switch key {
        case .title: return nil
        case .score: return entry?.score.flatMap { $0 > 0 ? $0 : nil }
        case .progress: return entry?.progress.map(Double.init)
        case .updated: return entry?.updatedAt.map(Double.init)
        // AniList numbers entries as they are added (its list page sorts by this too).
        case .added: return entry.map { Double($0.id) }
        case .started: return entry?.startedAt?.date?.timeIntervalSince1970
        case .completed: return entry?.completedAt?.date?.timeIntervalSince1970
        case .released: return media.startDate?.date?.timeIntervalSince1970
        case .averageScore: return media.averageScore.map(Double.init)
        case .popularity: return media.popularity.map(Double.init)
        }
    }
}

nonisolated struct WatchlistFilters: Equatable, Sendable {
    /// Words that must all be in one of the title's languages or a synonym.
    var text = ""
    var genres: [String] = []
    var format: String?
    var status: String?
    var country: String?
    /// The year it came out.
    var year: Int?

    static let formats = SearchFilters.formats + [("MUSIC", "Music")]
    static let statuses = SearchFilters.statuses + [("CANCELLED", "Cancelled")]
    static let countries = [("JP", "Japan"), ("KR", "South Korea"), ("CN", "China"), ("TW", "Taiwan")]

    /// The filters in use, without the text (it has its own field).
    var chips: [FilterChip] {
        var out = genres.map { FilterChip(id: "genre:\($0)", label: $0) }
        if let format { out.append(FilterChip(id: "format", label: Self.label(format, in: Self.formats))) }
        if let status { out.append(FilterChip(id: "status", label: Self.label(status, in: Self.statuses))) }
        if let country { out.append(FilterChip(id: "country", label: Self.label(country, in: Self.countries))) }
        if let year { out.append(FilterChip(id: "year", label: String(year))) }
        return out
    }

    var isEmpty: Bool { words.isEmpty && chips.isEmpty }

    mutating func remove(_ chip: FilterChip) {
        switch chip.id {
        case "format": format = nil
        case "status": status = nil
        case "country": country = nil
        case "year": year = nil
        default: genres.removeAll { chip.id == "genre:\($0)" }
        }
    }

    func apply(to media: [ALMedia]) -> [ALMedia] {
        isEmpty ? media : media.filter(matcher())
    }

    private var words: [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    private func matcher() -> (ALMedia) -> Bool {
        let words = words
        return { m in
            if let format, m.format != format { return false }
            if let status, m.status != status { return false }
            if let country, m.countryOfOrigin != country { return false }
            if let year, Self.year(of: m) != year { return false }
            if !genres.isEmpty {
                let own = m.genres ?? []
                guard genres.allSatisfy(own.contains) else { return false }
            }
            guard !words.isEmpty else { return true }
            let titles = ([m.title.romaji, m.title.english, m.title.native] + (m.synonyms ?? [])).compactMap { $0 }
            return words.allSatisfy { word in titles.contains { $0.localizedStandardContains(word) } }
        }
    }

    static func year(of media: ALMedia) -> Int? { media.startDate?.year ?? media.seasonYear }

    /// The years `media` came out in, newest first.
    static func years(in media: [ALMedia]) -> [Int] { Set(media.compactMap(year)).sorted(by: >) }

    private static func label(_ value: String, in choices: [(String, String)]) -> String {
        choices.first { $0.0 == value }?.1 ?? value
    }
}

/// The Filter button's popover on a Watchlist page.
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
