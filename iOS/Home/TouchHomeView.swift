//
//  TouchHomeView.swift
//  BocchiPlayer (iOS)
//
//  Home: what is trending, then the same rows as on the Mac, from the same feed.
//

import Combine
import SwiftUI
import KitaCore

struct TouchHomeView: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var reachability = ServerReachability.shared
    @ObservedObject private var feed = AnimeHomeFeed.shared
    /// The page's, from the screen's top to the tab bar.
    @State private var size = CGSize.zero

    private var hasBanner: Bool { !feed.banner.isEmpty || (feed.isLoading && settings.homeSections.contains(.trending)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if hasBanner { TouchHomeBanner(media: feed.banner, height: bannerHeight) }
                ForEach(settings.homeSections) { section in
                    HomeRow(section: section, episodes: episodes(section), media: feed.rows[section] ?? [])
                }
                if feed.isLoading, feed.rows.isEmpty {
                    DelayedLoadingIndicator().frame(maxWidth: .infinity, minHeight: 200)
                } else if feed.failed, feed.rows.values.allSatisfy(\.isEmpty) {
                    ContentUnavailableView("AniList can't be reached", systemImage: "wifi.slash",
                                           description: Text("Home will fill in once it answers again."))
                }
            }
            .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: hasBanner ? .top : [])
        .onGeometryChange(for: CGSize.self) { CGSize(width: $0.size.width, height: $0.size.height + $0.safeAreaInsets.top) } action: { size = $0 }
        .navigationTitle("Home")
        // No large one either: the banner's picture is there.
        .toolbarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AccountButton() } }
        .refreshable { await reload(.refresh) }
        .task(id: ReloadKey(server: appState.serverID, isOffline: reachability.isOffline,
                            revision: appState.watchStateRevision, sections: settings.homeSections)) { await reload(.fresh) }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            // The catalog patched its kept lists; Next Up and Continue Watching read them again.
            feed.applyKeptLists()
            Task { await reload(.fresh) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .episodeDataChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            Task { await feed.reloadEpisodeRows(server: appState.server) }
        }
        .onChange(of: appState.detailPath.isEmpty) { _, isBack in
            // From an anime's page, which has just fetched its episodes' titles and pictures.
            if isBack { Task { await feed.reloadEpisodeRows(server: appState.server) } }
        }
    }

    /// Not more than there is to see at once: a phone on its side is low.
    private var bannerHeight: CGFloat {
        let usual = min(max(size.width * 1.38, 480), 620)
        return size.height > 0 ? min(usual, max(size.height, 300)) : usual
    }

    private func reload(_ policy: CachePolicy) async {
        await feed.reload(server: appState.server, sections: settings.homeSections, policy: policy)
    }

    private func episodes(_ section: HomeSection) -> [MediaItem] {
        switch section {
        case .continueWatching: return feed.continueWatching
        case .nextUp: return feed.nextUp
        default: return []
        }
    }
}

private struct ReloadKey: Equatable {
    var server: ObjectIdentifier?
    var isOffline: Bool
    var revision: Int
    var sections: [HomeSection]
}

private struct HomeRow: View {
    let section: HomeSection
    @Shown var episodes: [MediaItem]
    let media: [ALMedia]
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !episodes.isEmpty {
            TouchShelf(title: section.title) {
                ForEach(episodes) { item in
                    ResumeCard(item: item, width: TouchLayout.episodeWidth(sizeClass, typeSize),
                               onRemove: section == .continueWatching ? { AppState.shared.clearResumePoint(of: item) } : nil)
                }
            }
        } else if !media.isEmpty {
            TouchShelf(title: section.title, onShowAll: showAll) {
                ForEach(media) { TouchPoster(media: $0, width: TouchLayout.posterWidth(sizeClass, typeSize)) }
            }
        }
    }

    private var showAll: (() -> Void)? {
        let navigation = TouchNavigation.shared
        func list(_ status: ALListStatus) -> () -> Void {
            { navigation.list = status; navigation.tab = .lists }
        }
        func browse(_ filters: SearchFilters) -> () -> Void {
            { navigation.open(.browse(title: section.title, filters)) }
        }
        switch section {
        case .watching: return list(.current)
        case .planning: return list(.planning)
        case .recentlyCompleted: return list(.completed)
        case .thisSeason:
            let now = AnimeSeason.current()
            return browse(SearchFilters(season: now.season, year: now.year))
        case .nextSeason:
            let next = AnimeSeason.next()
            return browse(SearchFilters(season: next.season, year: next.year))
        case .trending: return browse(SearchFilters(sort: "TRENDING_DESC"))
        case .airingNow: return browse(SearchFilters(status: "RELEASING"))
        case .popular: return browse(SearchFilters())
        case .continueWatching, .nextUp: return nil
        }
    }
}

/// AniList's anime for a search, in a grid that goes on as it is scrolled.
struct TouchBrowseView: View {
    let title: String
    let filters: SearchFilters
    @StateObject private var model = AnimeSearchModel()

    var body: some View {
        ScrollView {
            TouchPosterGrid(media: model.results, onReachEnd: model.loadMore)
                .padding(.vertical, 12)
        }
        .overlay {
            if model.results.isEmpty {
                if let error = model.error {
                    ContentUnavailableView("Couldn't load this", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if model.isLoading {
                    DelayedLoadingIndicator()
                }
            }
        }
        .navigationTitle(title)
        .toolbarTitleDisplayMode(.inline)
        .task(id: filters) { if model.results.isEmpty { await model.run(filters.search(text: "")) } }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged)) { note in
            if let id = note.object as? Int { model.refreshEntry(mediaId: id) }
        }
    }
}
