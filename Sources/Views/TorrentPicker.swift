//
//  TorrentPicker.swift
//  BocchiPlayer
//
//  The torrent picker (Shiru's torrent modal): what the sources found for an episode, with the best
//  one played after a countdown when auto-select is on.
//

import SwiftUI
import Combine
import KitaCore
import Anitomy

@MainActor
final class TorrentPickerPresenter: ObservableObject {
    static let shared = TorrentPickerPresenter()

    struct Request: Identifiable {
        let id = UUID()
        let media: ALMedia
        let episode: Int
        let search: SourceSearch
        let autoplay: Bool
        let completion: (TorrentResult?) -> Void
    }

    @Published var request: Request?
    /// "Choose Torrent…" is searching.
    @Published var isSearching = false

    /// Shows the picker and waits for a choice. Throws `CancellationError` when the user backs out.
    func pick(media: ALMedia, episode: Int, search: SourceSearch, autoplay: Bool) async throws -> TorrentResult {
        if let pending = request { pending.completion(nil) }
        let choice: TorrentResult? = await withCheckedContinuation { continuation in
            request = Request(media: media, episode: episode, search: search, autoplay: autoplay && search.best != nil) { result in
                continuation.resume(returning: result)
            }
        }
        guard let choice else { throw CancellationError() }
        return choice
    }

    func finish(_ result: TorrentResult?) {
        let pending = request
        request = nil
        pending?.completion(result)
    }

    /// "Choose Torrent…" on an anime's page: search, let the user pick, then play that episode.
    func choose(media: ALMedia, episode: Int) {
        isSearching = true
        Task {
            defer { isSearching = false }
            do {
                let zip = await AnimeCatalog.shared.aniZip.data(anilistId: media.id, malId: media.idMal)
                let search = try await SourceResolver.shared.search(media: media, episode: episode, zip: zip)
                let picked = try await pick(media: media, episode: episode, search: search, autoplay: false)
                SourceResolver.shared.override(picked, mediaId: media.id, episode: episode)
                // The anime plays from torrents from now on, until a stream is picked for it.
                StreamResolver.shared.setMode(.torrent, for: media.id)
                await Self.startEpisode(media: media, episode: episode)
            } catch is CancellationError {
            } catch {
                AppState.shared.errorMessage = error.localizedDescription
            }
        }
    }

    /// Plays an anime's episode, with the rest of its episodes queued after it.
    static func startEpisode(media: ALMedia, episode: Int) async {
        let server = AppState.shared.server
        let episodes = (try? await server?.episodes(seriesId: AnimeID.media(media.id).string, seasonId: nil)) ?? []
        if let item = episodes.first(where: { $0.episodeNumber == episode }) {
            PlaybackManager.shared.startPlayback(item: item, queue: episodes)
        } else if media.isMovie, let item = try? await server?.item(id: AnimeID.media(media.id).string) {
            PlaybackManager.shared.startPlayback(item: item)
        }
    }
}

struct TorrentPickerSheet: View {
    let request: TorrentPickerPresenter.Request
    @ObservedObject private var settings = BocchiSettings.shared
    @State private var sort: TorrentSort = .seeders
    @State private var filter = ""
    @State private var selection: TorrentResult.ID?
    @State private var countdown = 5
    @State private var counting: Bool
    @State private var showHidden = false

    init(request: TorrentPickerPresenter.Request) {
        self.request = request
        // The best is selected from the start, so choosing another row (not this) stops the countdown.
        _selection = State(initialValue: request.search.best?.id)
        _counting = State(initialValue: request.autoplay)
    }

    private var rows: [TorrentResult] {
        var list = TorrentRanker.sorted(request.search.results, by: sort)
        if showHidden { list += request.search.results.filter { $0.seeders == 0 } }
        if !filter.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(filter) } }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if counting, let best = request.search.best {
                HStack {
                    Image(systemName: "play.circle.fill").foregroundStyle(.tint)
                    Text("Playing **\(best.title)** in \(countdown)…").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose Another") { counting = false }
                }
                .padding(10)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            Table(rows, selection: $selection) {
                TableColumn("Release") { r in
                    HStack(spacing: 6) {
                        if r.id == request.search.best?.id { Image(systemName: "star.fill").foregroundStyle(.yellow).help("Best match") }
                        if r.isBatch { Text("Batch").font(.caption2.bold()).padding(.horizontal, 4).background(.purple.opacity(0.3), in: Capsule()) }
                        Text(r.title).lineLimit(1).truncationMode(.middle).help(r.title)
                    }
                }
                .width(min: 320, ideal: 520)
                TableColumn("Size") { r in Text(r.size > 0 ? ByteCountFormatter.string(fromByteCount: r.size, countStyle: .file) : "–").monospacedDigit() }
                    .width(80)
                TableColumn("Seeders") { r in Text("\(r.seeders)").monospacedDigit().foregroundStyle(r.seeders > 9 ? .green : .orange) }
                    .width(60)
                TableColumn("Leechers") { r in Text("\(r.leechers)").monospacedDigit() }
                    .width(60)
                TableColumn("Date") { r in Text(r.date.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "–") }
                    .width(90)
                TableColumn("Source") { r in Text(ExtensionStore.shared.sources.first { $0.id == r.sourceId }?.config.name ?? r.sourceId) }
                    .width(90)
            }
            .contextMenu(forSelectionType: TorrentResult.ID.self) { _ in } primaryAction: { ids in
                if let id = ids.first, let r = request.search.results.first(where: { $0.id == id }) { play(r) }
            }
            .frame(minHeight: 320)
            if !request.search.problems.isEmpty {
                Label(request.search.problems.joined(separator: " · "), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            footer
        }
        .padding(18)
        .frame(minWidth: 940, minHeight: 480)
        // A task, not a timer publisher kept on the view: this struct is made again whenever the
        // presenting view redraws, and a new publisher would start the second over each time.
        .task(id: counting) {
            while counting, countdown > 0 {
                guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                countdown -= 1
            }
            if counting, let best = request.search.best { play(best) }
        }
        .onChange(of: selection) { counting = false }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.media.title.display(settings.titleLanguage)).font(.headline)
                Text(request.media.isMovie ? "Movie" : "Episode \(request.episode)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(width: 180)
            Picker("Sort", selection: $sort) {
                ForEach(TorrentSort.allCases) { Text($0.label).tag($0) }
            }
            .fixedSize()
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Show results without seeders", isOn: $showHidden).toggleStyle(.checkbox)
            Spacer()
            Button("Cancel", role: .cancel) { TorrentPickerPresenter.shared.finish(nil) }
                .keyboardShortcut(.cancelAction)
            Button("Play") {
                if let id = selection, let r = request.search.results.first(where: { $0.id == id }) { play(r) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selection == nil)
        }
    }

    private func play(_ result: TorrentResult) {
        counting = false
        TorrentPickerPresenter.shared.finish(result)
    }
}
