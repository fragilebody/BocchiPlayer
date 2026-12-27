//
//  WatchlistModel.swift
//  BocchiPlayer
//
//  The signed-in user's lists, shared by the sidebar (how many are in each) and the
//  Watchlist pages.
//

import Foundation
import Observation

@Observable
final class WatchlistModel {
    static let shared = WatchlistModel()

    private(set) var lists: [ALListStatus: [ALMedia]] = [:] {
        didSet {
            // Kept apart from `lists`, so progress on one anime doesn't redraw the sidebar.
            let counts = lists.mapValues(\.count)
            if counts != self.counts { self.counts = counts }
        }
    }
    private(set) var counts: [ALListStatus: Int] = [:]
    private(set) var isLoading = false

    @ObservationIgnored private let catalog: AnimeCatalog
    /// Whose lists these are.
    @ObservationIgnored private var viewerID: String?
    @ObservationIgnored private var seenRefresh = 0

    init(catalog: AnimeCatalog = .shared) {
        self.catalog = catalog
        viewerID = catalog.viewer?.account
        lists = catalog.cachedLists() ?? [:]
    }

    /// The kept lists at once, then the service's when those are too old, or when View ▸ Refresh was
    /// chosen since the last time (`refreshToken` went up). Empty for a guest.
    func load(refreshToken: Int) async {
        let policy: CachePolicy = refreshToken != seenRefresh ? .refresh : .fresh
        seenRefresh = refreshToken
        let viewer = catalog.viewer?.account
        if viewer != viewerID {
            viewerID = viewer
            lists = catalog.cachedLists() ?? [:]
        }
        guard viewer != nil else { return }
        isLoading = true
        defer { isLoading = false }
        guard let fresh = try? await catalog.lists(policy: policy), catalog.viewer?.account == viewer else { return }
        if fresh != lists { lists = fresh }
    }

    /// The lists as the catalog patched them after a change the user made, without asking AniList.
    func applyKept() {
        guard let kept = catalog.cachedLists(), kept != lists else { return }
        lists = kept
    }
}
