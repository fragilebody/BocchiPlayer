//
//  TouchTorrentPicker.swift
//  BocchiPlayer (iOS)
//
//  Which torrent an episode plays from. The list grows as the sources answer; opened by Play, the best plays
//  by itself after a few seconds.
//

import SwiftUI
import KitaCore

struct TouchTorrentPicker: View {
    let request: TorrentPickerPresenter.Request
    @ObservedObject private var search: SourceSearch
    @ObservedObject private var settings = BocchiSettings.shared
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var countdown: PickerCountdown
    @State private var filter = ""
    @State private var showsSeedless = false

    init(request: TorrentPickerPresenter.Request) {
        self.request = request
        search = request.search
        _countdown = State(initialValue: PickerCountdown(isRunning: request.autoplay))
    }

    private var results: [TorrentResult] {
        var list = TorrentRanker.sorted(search.results, by: settings.torrentSort)
        if showsSeedless { list += search.results.filter { $0.seeders == 0 } }
        return filter.isEmpty ? list : list.filter { $0.title.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        let results = results
        NavigationStack {
            List {
                if countdown.isRunning, let best = search.best {
                    CountdownRow(title: best.title, seconds: countdown.waits(for: search) ? nil : countdown.seconds) { countdown.isRunning = false }
                }
                ForEach(results) { result in
                    Button { play(result) } label: { TorrentRow(result: result, isBest: result.id == search.best?.id) }
                        .buttonStyle(.plain)
                }
                if !search.isComplete || !search.problems.isEmpty { SearchNote(isSearching: !search.isComplete, problems: search.problems) }
            }
            .listStyle(.plain)
            // Reading the list is choosing by hand.
            .onScrollPhaseChange { _, phase in if phase == .interacting { countdown.isRunning = false } }
            .overlay {
                if results.isEmpty, search.isComplete {
                    if filter.isEmpty {
                        ContentUnavailableView("No Torrents", systemImage: "magnifyingglass",
                                               description: Text("Your sources have nothing with seeders for this."))
                    } else {
                        ContentUnavailableView.search(text: filter)
                    }
                }
            }
            .searchable(text: $filter, prompt: "Filter")
            .onChange(of: filter) { countdown.isRunning = false }
            .navigationTitle(request.media.title.display(titleLanguage))
            .navigationSubtitle(request.media.isMovie ? "Movie" : "Episode \(request.episode)")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .close) { TorrentPickerPresenter.shared.finish(nil) }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Sort", systemImage: "arrow.up.arrow.down") {
                        Picker("Sort By", selection: $settings.torrentSort) {
                            ForEach(TorrentSort.allCases) { Text($0.label).tag($0) }
                        }
                        Toggle("Show Results Without Seeders", isOn: $showsSeedless)
                    }
                }
            }
        }
        .modifier(CountingDown(request: request, countdown: $countdown, play: play))
    }

    private func play(_ result: TorrentResult) {
        countdown.isRunning = false
        TorrentPickerPresenter.shared.finish(result)
    }
}

private struct CountdownRow: View {
    let title: String
    /// Nil while it waits for the other sources.
    let seconds: Int?
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(seconds.map { "Playing the best in \($0)…" } ?? "Waiting for the other sources…")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button("Stop", action: stop).buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        .listRowBackground(Color.accentColor.opacity(0.14))
    }
}

private struct TorrentRow: View {
    let result: TorrentResult
    let isBest: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if isBest { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption).accessibilityLabel("Best match") }
                Text(result.title).font(.subheadline).lineLimit(3)
            }
            AdaptiveLine(spacing: 10) {
                Label(result.seeders.formatted(), systemImage: "arrow.up")
                    .foregroundStyle(result.seeders > 9 ? .green : .orange)
                    .accessibilityLabel("\(result.seeders) seeders")
                if result.size > 0 { Text(result.size.formatted(.byteCount(style: .file))) }
                if result.isBatch { Text("Batch") }
                if let date = result.date { Text(date.formatted(date: .abbreviated, time: .omitted)) }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(TorrentSources.name(of: result.sourceId))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
            .labelIconToTitleSpacing(2)
            .lineLimit(1)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct SearchNote: View {
    let isSearching: Bool
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isSearching { HStack(spacing: 8) { ProgressView(); Text("Still searching…") } }
            if !problems.isEmpty { Label(problems.joined(separator: " · "), systemImage: "exclamationmark.triangle") }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .listRowSeparator(.hidden)
    }
}
