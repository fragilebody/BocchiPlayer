//
//  BocchiRouter.swift
//  BocchiPlayer
//
//  Links into the app (magnet links, bocchiplayer:// URLs) and app-wide sheets.
//

import SwiftUI
import Combine
import KitaCore

@MainActor
final class BocchiRouter: ObservableObject {
    static let shared = BocchiRouter()

    @Published var isShowingOpenMagnet = false
    @Published var isShowingLibraryFolders = false
    /// The Library's file whose anime the user is choosing.
    @Published var choosingAnime: LibraryFile?

    func open(_ url: URL) {
        switch url.scheme?.lowercased() {
        case "magnet":
            play(magnet: url.absoluteString)
        default:
            break
        }
    }

    /// Plays the largest video in the torrent a magnet link names.
    func play(magnet: String, fileIndex: Int? = nil) {
        let direct = DirectTorrentID(magnet: magnet.trimmingCharacters(in: .whitespacesAndNewlines), fileIndex: fileIndex)
        PlaybackManager.shared.startPlayback(item: direct.item)
    }

    /// Plays an episode (`al:<id>:<episode>`) through the sources, with the anime's other episodes
    /// queued after it.
    func play(episodeId: String) {
        guard let parsed = AnimeID(episodeId) else { return }
        Task {
            // At launch (a notification's Play button opening the app) sign-in may not have run yet.
            for _ in 0..<50 where AppState.shared.server == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let episodes = (try? await AppState.shared.server?.episodes(seriesId: AnimeID.media(parsed.mediaId).string, seasonId: nil)) ?? []
            if let item = episodes.first(where: { $0.id == episodeId }) {
                PlaybackManager.shared.startPlayback(item: item, queue: episodes)
            } else {
                BocchiNavigation.shared.show(mediaId: parsed.mediaId)
            }
        }
    }
}
