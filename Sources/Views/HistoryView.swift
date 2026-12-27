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
        .pageSearch(text: $filter, prompt: "Filter by title")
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
            Text("This empties the History page. Episodes stay watched, and you can still resume the ones you started. \(AppState.shared.listService.displayName) isn't changed. This can't be undone.")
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
