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
    private let preparer: TorrentPreparer

    /// - Parameter preparer: What joins the swarm of the picker's best torrent (tests); the app's when nil.
    init(preparer: TorrentPreparer? = nil) { self.preparer = preparer ?? .shared }

    /// Shows the picker and waits for a choice. Throws `CancellationError` when the user backs out.
    func pick(media: ALMedia, episode: Int, search: SourceSearch, autoplay: Bool) async throws -> TorrentResult {
        // The search is over once there is something to pick from.
        isSearching = false
        // As if the user had closed the one still open: what it prepared goes with it.
        finish(nil)
        let choice: TorrentResult? = await withCheckedContinuation { continuation in
            request = Request(media: media, episode: episode, search: search, autoplay: autoplay && search.best != nil) { result in
                continuation.resume(returning: result)
            }
        }
        guard let choice else { throw CancellationError() }
        return choice
    }

    func finish(_ result: TorrentResult?) {
        guard let pending = request else { return }
        request = nil
        // One that is kept goes on, for when the torrent picked gives nothing.
        if !SourceResolver.shared.keeps(pending.search) { pending.search.cancel() }
        // One that was chosen goes on where preparing it got to.
        if result == nil, pending.autoplay { preparer.drop() }
        pending.completion(result)
    }

    /// "Choose Torrent…" on an anime's page: search, let the user pick, then play that episode.
    /// - Parameter dead: The torrent that was to play and gives nothing. The user picks from what was found for
    ///   the episode a moment ago, if anything was, and it goes last there.
    func choose(media: ALMedia, episode: Int, insteadOf dead: String? = nil) {
        guard request == nil else { return }
        let known = dead == nil ? nil : SourceResolver.shared.keptSearch(mediaId: media.id, episode: episode)
        isSearching = known == nil
        Task {
            defer { isSearching = false }
            do {
                let search: SourceSearch
                if let known {
                    search = known
                } else {
                    let zip = await AnimeCatalog.shared.aniZip.data(anilistId: media.id, malId: media.idMal, needing: episode, needingIDs: true,
                                                                    waitingAtMost: BocchiConstants.Cache.playbackDataWait)
                    search = try await SourceResolver.shared.search(media: media, episode: episode, zip: zip)
                    SourceResolver.shared.keep(search, mediaId: media.id, episode: episode)
                }
                if let dead { search.avoiding.insert(dead) }
                let picked = try await pick(media: media, episode: episode, search: search, autoplay: false)
                if let dead, TorrentRanker.infoHash(of: picked) != dead { SourceResolver.shared.giveUp(dead) }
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
    /// May still be going on; what it finds joins the list.
    @ObservedObject private var search: SourceSearch
    @ObservedObject private var settings = BocchiSettings.shared
    @State private var filter = ""
    @State private var selection: TorrentResult.ID?
    /// Until the user picks a row, the selection goes along when a better torrent comes in.
    @State private var followsBest = true
    @State private var countdown = 5
    /// How many more seconds the countdown waits for sources that haven't answered.
    @State private var patience = 15
    @State private var counting: Bool
    @State private var showHidden = false

    init(request: TorrentPickerPresenter.Request) {
        self.request = request
        search = request.search
        // The best is selected from the start; choosing another row stops the countdown.
        _selection = State(initialValue: request.search.best?.id)
        _counting = State(initialValue: request.autoplay)
    }

    private var rows: [TorrentResult] {
        var list = TorrentRanker.sorted(search.results, by: settings.torrentSort)
        if showHidden { list += search.results.filter { $0.seeders == 0 } }
        if !filter.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(filter) } }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            PickerSheetHeader(media: request.media, episode: request.episode) {
                TextField("Filter", text: $filter, prompt: Text("Filter"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Menu {
                    Picker("Sort By", selection: $settings.torrentSort) {
                        ForEach(TorrentSort.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Show Results Without Seeders", isOn: $showHidden)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
                }
                .fixedSize()
                .help("Sort")
            }
            if counting, let best = search.best { countdownBar(best) }
            table
            footnote
        }
        .frame(minWidth: 940, minHeight: 520)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { TorrentPickerPresenter.shared.finish(nil) }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Play") {
                    if let id = selection, let r = search.results.first(where: { $0.id == id }) { play(r) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        // A task, not a timer publisher kept on the view: this struct is made again whenever the
        // presenting view redraws, and a new publisher would start the second over each time.
        .task(id: counting) {
            while counting, countdown > 0 {
                guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                if waitsForSources { patience -= 1 } else { countdown -= 1 }
            }
            if counting, let best = search.best { play(best) }
        }
        .onChange(of: search.best?.id, initial: true) {
            if followsBest { selection = search.best?.id }
            // It plays in a few seconds: by then it has peers. (The search may go on while the sheet closes, and
            // what is prepared then would stay unnoticed.)
            if counting, isOpen, let best = search.best {
                TorrentPreparer.shared.prepare(best)
                TorrentPreparer.shared.setIsAboutToPlay(isAboutToPlay)
            }
        }
        .onChange(of: isAboutToPlay) {
            // Choosing one ends the countdown as well, and that one is about to play.
            guard isOpen else { return }
            TorrentPreparer.shared.setIsAboutToPlay(isAboutToPlay)
        }
    }

    /// Nothing was chosen yet, nor was it cancelled.
    private var isOpen: Bool { TorrentPickerPresenter.shared.request?.id == request.id }

    /// The seconds are counting down, and nobody has stepped in.
    private var isAboutToPlay: Bool { counting && !waitsForSources }

    private var waitsForSources: Bool { !search.allAnswered && patience > 0 }

    private func countdownBar(_ best: TorrentResult) -> some View {
        HStack(spacing: 10) {
            Text(waitsForSources ? "Waiting for the other sources before playing the best…" : "Playing **\(best.title)** in \(countdown)…")
                .lineLimit(1).truncationMode(.middle).monospacedDigit()
            Spacer()
            Button("Choose Another") { counting = false }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.tint.quaternary)
    }

    private var table: some View {
        Table(rows, selection: Binding { selection } set: { picked in
            guard picked != selection else { return }
            selection = picked
            followsBest = false
            counting = false
        }) {
            TableColumn("Release") { r in
                HStack(spacing: 6) {
                    if r.id == search.best?.id {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).help("Best match").accessibilityLabel("Best match")
                    }
                    Text(r.title).lineLimit(1).truncationMode(.middle).help(r.title)
                    if r.isBatch {
                        Text("Batch").font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quaternary, in: .capsule)
                    }
                }
            }
            .width(min: 320, ideal: 460)
            TableColumn("Size") { r in Text(r.size > 0 ? r.size.formatted(.byteCount(style: .file)) : "–").monospacedDigit() }
                .width(80)
            TableColumn("Seeders") { r in Text(r.seeders.formatted()).monospacedDigit().foregroundStyle(r.seeders > 9 ? .green : .orange) }
                .width(60)
            TableColumn("Leechers") { r in Text(r.leechers.formatted()).monospacedDigit() }
                .width(60)
            TableColumn("Date") { r in Text(r.date.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "–") }
                .width(90)
            TableColumn("Source") { r in Text(TorrentSources.name(of: r.sourceId)) }
                .width(90)
        }
        .contextMenu(forSelectionType: TorrentResult.ID.self) { _ in } primaryAction: { ids in
            if let id = ids.first, let r = search.results.first(where: { $0.id == id }) { play(r) }
        }
        .overlay {
            if rows.isEmpty {
                if filter.isEmpty {
                    ContentUnavailableView("No Torrents", systemImage: "magnifyingglass",
                                           description: Text("Your sources have nothing with seeders for this."))
                } else {
                    ContentUnavailableView.search(text: filter)
                }
            }
        }
    }

    /// Whether more may come, and the sources that failed.
    @ViewBuilder private var footnote: some View {
        if !search.isComplete {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Still searching…").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        if !search.problems.isEmpty {
            Label(search.problems.joined(separator: " · "), systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
    }

    private func play(_ result: TorrentResult) {
        counting = false
        TorrentPickerPresenter.shared.finish(result)
    }
}

/// The top of the torrent and stream pickers: what is being picked for, and the sheet's controls.
struct PickerSheetHeader<Controls: View>: View {
    let media: ALMedia
    let episode: Int
    @ViewBuilder let controls: Controls
    @Environment(\.titleLanguage) private var titleLanguage

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(media.title.display(titleLanguage)).font(.headline).lineLimit(1)
                Text(media.isMovie ? "Movie" : "Episode \(String(episode))").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            controls
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}
