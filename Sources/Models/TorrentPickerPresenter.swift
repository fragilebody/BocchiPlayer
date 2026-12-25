//
//  TorrentPickerPresenter.swift
//  BocchiPlayer
//
//  Which episode the torrent picker is open for, and what comes of the choice.
//

import Foundation
import Combine
import KitaCore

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
    /// The one `pick` waits for. A sheet pulled down has emptied `request` already.
    private var pending: Request?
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
            pending = Request(media: media, episode: episode, search: search, autoplay: autoplay && search.best != nil) { result in
                continuation.resume(returning: result)
            }
            request = pending
        }
        guard let choice else { throw CancellationError() }
        return choice
    }

    func finish(_ result: TorrentResult?) {
        guard let pending else { return }
        self.pending = nil
        request = nil
        // One that is kept goes on, for when the torrent picked gives nothing.
        if !SourceResolver.shared.keeps(pending.search) { pending.search.cancel() }
        // One that was chosen goes on where preparing it got to.
        if result == nil, pending.autoplay { preparer.drop() }
        pending.completion(result)
    }

    /// The sheet is gone. Another may be open by now.
    func sheetClosed() {
        if request == nil { finish(nil) }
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
