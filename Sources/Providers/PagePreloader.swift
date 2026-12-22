//
//  PagePreloader.swift
//  BocchiPlayer
//
//  Fetches an anime's page while the pointer rests on its card: TMDB's and ani.zip's data, the artwork
//  and the first episode pictures, so the page is complete when it slides in. One card at a time, and
//  AniList is never asked: it allows few requests, and the cards carry what the page needs of it.
//

import Foundation
import SwiftUI
import KitaCore

@MainActor
final class PagePreloader {
    static let shared = PagePreloader { await PagePreloader.load($0) }

    /// How long the pointer rests on a card before its page is fetched: moving across a row shouldn't.
    static let rest: Duration = .milliseconds(200)

    private let load: (AnimeID) async -> Void
    private var pointed: AnimeID?
    private var work: Task<Void, Never>?

    init(load: @escaping (AnimeID) async -> Void) { self.load = load }

    /// The pointer came over the card of `page` (an anime, or the episode it opens on), or left it.
    func pointer(isOver: Bool, _ page: AnimeID) {
        // The next card can report the pointer before this one says it left.
        guard isOver || page == pointed else { return }
        work?.cancel()
        pointed = isOver ? page : nil
        guard isOver else { return }
        work = Task {
            try? await Task.sleep(for: Self.rest)
            if !Task.isCancelled { await load(page) }
        }
    }

    private static func load(_ page: AnimeID) async {
        guard !ServerReachability.shared.isOffline, let media = await kept(page.mediaId) else { return }
        await fetchData(of: media)
        guard !Task.isCancelled, let server = AppState.shared.server as? MediaServerKnownPages,
              let known = server.knownPage(id: AnimeID.media(media.id).string) else { return }
        var pictures = [Artwork.request(known.item, .backdrop, width: AppConstants.Images.backdropWidth),
                        Artwork.request(known.item, .logo, width: AppConstants.Images.logoWidth)]
        let selected = ItemDetailModel.episodeToSelect(in: known.episodes, preferred: [page.string])
        pictures += ItemDetailModel.firstSeen(of: known.episodes, selected: selected)
            .map { Artwork.request($0, .thumb, width: AppConstants.Images.detailEpisodeThumbWidth) }
        await fetch(pictures.compactMap { $0 })
    }

    @concurrent private nonisolated static func kept(_ mediaId: Int) async -> ALMedia? { AnimeCatalog.shared.cached(mediaId) }

    /// Goes on when the pointer leaves: what was asked for is kept.
    @concurrent private nonisolated static func fetchData(of media: ALMedia) async {
        let aniZip = AnimeCatalog.shared.aniZip
        async let zip = aniZip.data(anilistId: media.id, malId: media.idMal, waitingAtMost: BocchiConstants.Cache.preloadWait)
        // A film may only be found at TMDB through ani.zip's ids.
        let mappings = media.isMovie ? await zip?.mappings : aniZip.kept(anilistId: media.id)?.mappings
        _ = await TMDBMetadata.details(for: media, mappings: mappings, waitingAtMost: BocchiConstants.Cache.preloadWait)
        _ = await zip
    }

    @concurrent private nonisolated static func fetch(_ pictures: [ArtworkRequest]) async {
        await withTaskGroup(of: Void.self) { group in
            for picture in pictures { group.addTask { _ = await ImageStore.shared.image(for: picture) } }
        }
    }
}

extension View {
    /// Fetches the page this card opens while the pointer rests on it.
    func preloadsPage(_ page: AnimeID?) -> some View {
        onHover { isOver in if let page { PagePreloader.shared.pointer(isOver: isOver, page) } }
    }
}
