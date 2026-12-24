//
//  AnimePageModel.swift
//  BocchiPlayer
//
//  The AniList side of an anime's page: its entry, related anime and recommendations.
//

import Foundation
import Combine
import KitaCore

/// The AniList side of the page.
@MainActor
final class AnimePageModel: ObservableObject {
    let mediaId: Int?
    @Published private(set) var media: ALMedia? { didSet { derive() } }
    /// Worked out when `media` changes, not on each redraw of the page.
    @Published private(set) var relations: [ALRelationEdge] = []
    @Published private(set) var recommendations: [ALMediaSummary] = []

    private let catalog: AnimeCatalog

    init(mediaId: Int?, catalog: AnimeCatalog = .shared) {
        self.mediaId = mediaId
        self.catalog = catalog
        media = mediaId.flatMap { catalog.inMemory($0) }
        derive()
    }

    private func derive() {
        let relations = (media?.relations?.edges ?? []).filter { $0.node.type == "ANIME" }
            .sorted { Self.relationOrder($0.relationType) < Self.relationOrder($1.relationType) }
        let recommendations = (media?.recommendations?.nodes ?? []).compactMap(\.mediaRecommendation)
            .filter { BocchiSettings.showAdult || $0.isAdult != true }
        if relations != self.relations { self.relations = relations }
        if recommendations != self.recommendations { self.recommendations = recommendations }
    }

    func load(policy: CachePolicy = .fresh) async {
        guard let mediaId else { return }
        guard let fresh = try? await catalog.media(mediaId, policy: policy) else { return }
        await AppState.shared.pageSlide.untilStill()
        if !Task.isCancelled, fresh != media { media = fresh }
    }

    func refreshFromCatalog() {
        guard let mediaId else { return }
        media = catalog.cached(mediaId) ?? media
    }

    private static func relationOrder(_ type: String?) -> Int {
        ["PREQUEL", "SEQUEL", "PARENT", "SIDE_STORY", "ALTERNATIVE", "SPIN_OFF", "SUMMARY"].firstIndex(of: type ?? "") ?? 99
    }
}
