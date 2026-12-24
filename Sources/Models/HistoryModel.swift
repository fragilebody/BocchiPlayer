//
//  HistoryModel.swift
//  BocchiPlayer
//
//  What was played here, latest first and by day. Each episode is there once, at the last time it was
//  played (`WatchHistory.viewings`).
//

import Foundation
import Observation
import KitaCore

/// An episode played here.
struct HistoryRow: Identifiable, Equatable {
    var id: String
    var media: ALMedia
    var episode: Int
    var entry: WatchHistory.Entry
    var date: Date

    /// Playing it goes on from where it was left, also when it is marked watched (as on Home).
    var canResume: Bool { entry.resumeSeconds >= WatchHistory.viewingThreshold && entry.durationSeconds > 0 }
    var progress: Double? { canResume ? entry.resumeSeconds / entry.durationSeconds : nil }

    /// "Ep 11 of 12 · 12:33 AM · 12m left"
    var detail: String {
        var parts = [media.episodeLabel(episode), date.formatted(date: .omitted, time: .shortened)].compactMap { $0 }
        if canResume {
            parts.append("\(max(1, Int(((entry.durationSeconds - entry.resumeSeconds) / 60).rounded())))m left")
        } else if entry.isPlayed {
            parts.append("Watched")
        }
        return parts.joined(separator: " · ")
    }
}

struct HistoryDay: Identifiable, Equatable {
    var day: Date
    /// "Today", "Yesterday"; nil for the weekday.
    var name: String?
    /// Over the first day of each month before this one.
    var monthTitle: String?
    var rows: [HistoryRow]
    var id: Date { day }

    /// `rows` (latest first) by day, those whose anime has `filter` in one of its titles.
    static func grouped(_ rows: [HistoryRow], matching filter: String = "", now: Date = Date(), calendar: Calendar = .current) -> [HistoryDay] {
        let filter = filter.trimmingCharacters(in: .whitespaces)
        var days: [HistoryDay] = []
        var month = calendar.dateComponents([.year, .month], from: now)
        for row in rows {
            guard filter.isEmpty || (row.media.title.all + (row.media.synonyms ?? [])).contains(where: { $0.localizedStandardContains(filter) })
            else { continue }
            let day = calendar.startOfDay(for: row.date)
            if days.last?.day == day {
                days[days.count - 1].rows.append(row)
                continue
            }
            let itsMonth = calendar.dateComponents([.year, .month], from: day)
            var title: String?
            if itsMonth != month {
                let isThisYear = itsMonth.year == calendar.component(.year, from: now)
                title = day.formatted(isThisYear ? .dateTime.month(.wide) : .dateTime.month(.wide).year())
                month = itsMonth
            }
            let ago = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: now)).day
            days.append(HistoryDay(day: day, name: ago == 0 ? "Today" : ago == 1 ? "Yesterday" : nil, monthTitle: title, rows: [row]))
        }
        return days
    }
}

@Observable
final class HistoryModel {
    private(set) var rows: [HistoryRow] = []
    private(set) var isLoading = false
    private(set) var error: String?
    @ObservationIgnored private let history: WatchHistory
    @ObservationIgnored private let catalog: AnimeCatalog

    init(history: WatchHistory = .shared, catalog: AnimeCatalog = .shared) {
        self.history = history
        self.catalog = catalog
    }

    /// What is known at once; then the anime nothing is kept of, from AniList.
    func load() async {
        var known: [Int: ALMedia] = Dictionary(rows.map { ($0.media.id, $0.media) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(history.viewings.compactMap { AnimeID($0.id)?.mediaId })
        for id in ids { known[id] = catalog.inMemory(id) ?? catalog.cached(id) ?? known[id] }
        show(known)
        let missing = ids.filter { known[$0] == nil }.sorted()
        error = nil
        guard !missing.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            for start in stride(from: 0, to: missing.count, by: 50) {
                let some = Array(missing[start..<min(start + 50, missing.count)])
                for media in try await catalog.search(ALSearch(ids: some), perPage: 50).media { known[media.id] = media }
            }
        } catch {
            if !(error is CancellationError) { self.error = error.localizedDescription }
        }
        show(known)
    }

    /// The history as it is now: it may have changed while AniList was asked.
    private func show(_ media: [Int: ALMedia]) {
        let rows = history.viewings.compactMap { viewing -> HistoryRow? in
            guard let id = AnimeID(viewing.id), let episode = id.episode, let media = media[id.mediaId] else { return nil }
            return HistoryRow(id: viewing.id, media: media, episode: episode, entry: viewing.entry, date: viewing.at)
        }
        if rows != self.rows { self.rows = rows }
    }

    func remove(_ row: HistoryRow) {
        history.hideViewings([row.id])
        rows.removeAll { $0.id == row.id }
    }

    func clear() {
        history.hideViewings()
        rows = []
    }
}
