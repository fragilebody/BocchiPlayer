//
//  HistoryView.swift
//  BocchiPlayer
//
//  What was played on this Mac, latest first and grouped by day. Each episode is there once, at the
//  last time it was played (`WatchHistory.viewings`).
//

import SwiftUI
import Combine
import KitaCore

struct HistoryView: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var navigation = BocchiNavigation.shared
    @Environment(\.isPageCovered) private var isCovered
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var model = HistoryModel()
    @State private var filter = ""
    @State private var isConfirmingClear = false
    @FocusState private var isFilterFocused: Bool

    var body: some View {
        let days = HistoryDay.grouped(model.rows, matching: filter)
        QuietScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(days) { day in
                    if let month = day.monthTitle { Text(month).font(.title3.bold()).padding(.top, 24) }
                    DayRow(day: day.day, name: day.name, isLast: day.id == days.last?.id) {
                        DayCards(items: day.rows) { HistoryCard(row: $0, onRemove: model.remove) }
                    }
                }
                if days.isEmpty { placeholder.frame(maxWidth: .infinity, minHeight: 400) }
            }
            .padding([.horizontal, .bottom], AppConstants.Layout.contentPadding)
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .navigationTitle("History")
        .navigationSubtitle(subtitle(shown: days.reduce(0) { $0 + $1.rows.count }))
        .searchable(text: $filter, placement: .toolbar, prompt: "Filter by title")
        .searchFocused($isFilterFocused)
        .takesFindFocus($isFilterFocused)
        .toolbar {
            if !isCovered {
                ToolbarItem(placement: .primaryAction) {
                    Button { isConfirmingClear = true } label: { Label("Clear History…", systemImage: "trash") }
                        .help("Clear History…")
                        .disabled(model.rows.isEmpty)
                }
            }
        }
        .confirmationDialog("Clear your history?", isPresented: $isConfirmingClear) {
            Button("Clear History", role: .destructive) { model.clear() }
        } message: {
            Text("This empties the History page. Episodes stay watched, and you can still resume the ones you started. AniList isn't changed. This can't be undone.")
        }
        // Again after something was played, marked or refreshed.
        .task(id: "\(appState.serverID)-\(appState.watchStateRevision)-\(navigation.refreshToken)") { await model.load() }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            Task { await model.load() }
        }
    }

    private func subtitle(shown: Int) -> String {
        let all = model.rows.count
        guard all > 0 else { return "" }
        let episodes = all == 1 ? "episode" : "episodes"
        return filter.isEmpty ? "\(all.formatted()) \(episodes)" : "\(shown.formatted()) of \(all.formatted()) \(episodes)"
    }

    @ViewBuilder
    private var placeholder: some View {
        if !model.rows.isEmpty {
            ContentUnavailableView.search(text: filter)
        } else if model.isLoading {
            DelayedLoadingIndicator().controlSize(.large)
        } else if let error = model.error {
            ContentUnavailableView("Couldn't load your history", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ContentUnavailableView("No History", systemImage: BocchiSection.history.systemImage,
                                   description: Text("Episodes you play on this Mac show up here."))
        }
    }
}

/// An episode played here.
struct HistoryRow: Identifiable, Equatable {
    var id: String
    var media: ALMedia
    var episode: Int
    var entry: WatchHistory.Entry
    var date: Date

    /// Playing it goes on from where it was left.
    var canResume: Bool { entry.resumeSeconds >= WatchHistory.viewingThreshold && entry.durationSeconds > 0 }
    /// Started and not finished. A watched one only counts when it is being rewatched, as on Home:
    /// opened again for a moment, it stays watched.
    var isInProgress: Bool { canResume && (!entry.isPlayed || ListProgress.isRewatch(startedAt: entry.updatedAt, of: media)) }
    var progress: Double? { isInProgress ? entry.resumeSeconds / entry.durationSeconds : nil }

    /// "Ep 11 of 12 · 12:33 AM · 12m left"
    var detail: String {
        var parts = [media.episodeLabel(episode), date.formatted(date: .omitted, time: .shortened)].compactMap { $0 }
        if isInProgress {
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
        for id in ids { known[id] = catalog.cached(id) ?? known[id] }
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

private struct HistoryCard: View {
    let row: HistoryRow
    let onRemove: (HistoryRow) -> Void

    var body: some View {
        DayCard(media: row.media, detail: row.detail, progress: row.progress) {
            BocchiNavigation.shared.show(row.media, episode: row.episode)
        } menu: {
            Button(row.canResume ? "Resume" : "Play") { BocchiRouter.shared.play(episodeId: row.id) }
            Button("Show Anime") { BocchiNavigation.shared.show(row.media, episode: row.episode) }
            Divider()
            Button("Remove from History") { onRemove(row) }
        }
    }
}
