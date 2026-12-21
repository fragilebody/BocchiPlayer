//
//  AnimeHomeView.swift
//  BocchiPlayer
//
//  Home: a banner of what is trending, then rows (Shiru's sections): Continue Watching and Next Up
//  as KitaPlayer has them, the user's lists, and AniList's seasonal and popular charts. Each row
//  shows what was kept from last time at once and replaces it when AniList answers.
//

import SwiftUI
import AppKit
import QuartzCore
import Combine
import os
import KitaCore

nonisolated enum AnimeSeason {
    static let names = ["WINTER", "SPRING", "SUMMER", "FALL"]

    static func current(_ date: Date = Date()) -> (season: String, year: Int) {
        let c = Calendar.current.dateComponents([.month, .year], from: date)
        return (names[((c.month ?? 1) - 1) / 3], c.year ?? 2026)
    }

    static func next(_ date: Date = Date()) -> (season: String, year: Int) {
        let now = current(date)
        let index = names.firstIndex(of: now.season)!
        return index == 3 ? (names[0], now.year + 1) : (names[index + 1], now.year)
    }

    static func label(_ season: String) -> String { season.prefix(1) + season.dropFirst().lowercased() }
}

@MainActor
final class AnimeHomeFeed: ObservableObject {
    /// One feed for the app's life, so going back to Home shows it as it was.
    static let shared = AnimeHomeFeed()

    @Published var continueWatching: [MediaItem] = []
    @Published var nextUp: [MediaItem] = []
    @Published var rows: [HomeSection: [ALMedia]] = [:]
    @Published var banner: [ALMedia] = []
    @Published var isLoading = false
    @Published var failed = false

    private let catalog = AnimeCatalog.shared
    static let listRowLimit = 30

    func search(for section: HomeSection) -> ALSearch? {
        var s: ALSearch
        switch section {
        case .trending: s = ALSearch(sort: ["TRENDING_DESC", "POPULARITY_DESC"])
        case .airingNow: s = ALSearch(sort: ["POPULARITY_DESC"], statuses: ["RELEASING"])
        case .thisSeason:
            let now = AnimeSeason.current()
            s = ALSearch(sort: ["POPULARITY_DESC"], season: now.season, seasonYear: now.year)
        case .nextSeason:
            let next = AnimeSeason.next()
            s = ALSearch(sort: ["POPULARITY_DESC"], season: next.season, seasonYear: next.year)
        case .popular: s = ALSearch(sort: ["POPULARITY_DESC"])
        default: return nil
        }
        if !BocchiSettings.showAdult { s.isAdult = false }
        return s
    }

    /// Rows from what was kept at once, then AniList for the rows whose kept answer is too old
    /// (`.fresh`), or for every row (`.refresh`). What was kept (rows, banner, Continue Watching and
    /// Next Up as they were last time) is in place before anything is asked, so the page doesn't
    /// shift as answers come in.
    func reload(server: (any MediaServer)?, sections: [HomeSection], policy: CachePolicy = .fresh) async {
        isLoading = true
        failed = false
        defer { isLoading = false }
        for section in sections {
            if let s = search(for: section), rows[section] == nil, let kept = catalog.cachedSearch(s, perPage: 25) {
                rows[section] = kept
            }
        }
        if let lists = catalog.cachedLists() { applyLists(lists) }
        updateBanner()
        if let caching = server as? CachingMediaServer {
            if continueWatching.isEmpty, let kept = await caching.cachedContinueWatching(limit: AppConstants.API.resumeLimit) {
                continueWatching = kept
            }
            if nextUp.isEmpty, let kept = await caching.cachedNextUp(limit: AppConstants.API.nextUpLimit) { nextUp = kept }
        }

        // Started together, awaited in turn: not a task group, which an optimized build let end
        // before its main-actor children did (see `SourceResolver.search`).
        var work = episodeRowWork(server: server)
        if catalog.isSignedIn {
            work.append(Task { @MainActor in
                if let lists = try? await self.catalog.lists(policy: policy) { self.applyLists(lists) }
            })
        }
        for section in sections {
            guard let s = search(for: section) else { continue }
            work.append(Task { @MainActor in
                do {
                    self.rows[section] = try await self.catalog.search(s, perPage: 25, policy: policy).media
                } catch {
                    if self.rows[section] == nil { self.failed = true }
                }
                if section == .trending { self.updateBanner() }
            })
        }
        for task in work { await task.value }
        prefetchBannerBackdrops()
    }

    /// Continue Watching and Next Up again, without the other rows: after an anime's page (which
    /// fetched its episodes' titles and pictures) or once late episode data came in. Cheap: the
    /// lists and episode data come from what is kept.
    func reloadEpisodeRows(server: (any MediaServer)?) async {
        for task in episodeRowWork(server: server) { await task.value }
    }

    private func episodeRowWork(server: (any MediaServer)?) -> [Task<Void, Never>] {
        guard let server else { return [] }
        return [
            Task { @MainActor in
                if let items = try? await server.continueWatching(limit: AppConstants.API.resumeLimit),
                   items != self.continueWatching { self.continueWatching = items }
            },
            Task { @MainActor in
                if let items = try? await server.nextUp(limit: AppConstants.API.nextUpLimit),
                   items != self.nextUp { self.nextUp = items }
            },
        ]
    }

    /// The banner's anime: the trending row's with a banner picture. Left alone while they're the same.
    private func updateBanner() {
        let media = Array((rows[.trending] ?? []).filter { $0.bannerImage != nil }.prefix(8))
        if media != banner { banner = media }
    }

    /// TMDB's series for each banner anime, so its backdrop is there when the banner turns to it.
    private func prefetchBannerBackdrops() {
        guard TMDBClient.shared.isEnabled else { return }
        for media in banner {
            Task.detached(priority: .utility) {
                _ = await TMDBMetadata.details(for: media, mappings: AniZipClient.shared.kept(anilistId: media.id)?.mappings,
                                               includesEpisodes: false)
            }
        }
    }

    /// The lists and cards as kept now (after a change the user made), without asking AniList.
    func applyKeptLists() {
        if let lists = catalog.cachedLists() { applyLists(lists) }
        for (section, items) in rows {
            var updated = items
            var changed = false
            for index in updated.indices {
                if let fresh = catalog.cached(updated[index].id), fresh != updated[index] {
                    updated[index] = fresh
                    changed = true
                }
            }
            if changed { rows[section] = updated }
        }
    }

    private func applyLists(_ lists: [ALListStatus: [ALMedia]]) {
        // A row is a glance; Show All opens the whole list.
        rows[.watching] = Array(((lists[.current] ?? []) + (lists[.repeating] ?? [])).prefix(Self.listRowLimit))
        rows[.planning] = Array((lists[.planning] ?? []).prefix(Self.listRowLimit))
        rows[.recentlyCompleted] = Array((lists[.completed] ?? []).prefix(Self.listRowLimit))
    }
}

struct AnimeHomeView: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var reachability = ServerReachability.shared
    @ObservedObject private var feed = AnimeHomeFeed.shared
    @ObservedObject private var navigation = BocchiNavigation.shared
    @Environment(\.isPageCovered) private var isPageCovered
    @State private var seenRefresh = BocchiNavigation.shared.refreshToken
    /// The rows have scrolled up to the toolbar, past the banner.
    @State private var isPastBanner = false

    /// The banner's picture runs up behind the toolbar, which then has no title or backing of its own.
    private var isToolbarOverBanner: Bool { hasBannerSlot && !isPastBanner }

    /// The banner, or its placeholder while its anime load for the first time: the rows below
    /// stay where they are when it comes.
    private var hasBannerSlot: Bool {
        !feed.banner.isEmpty || showsBannerPlaceholder
    }

    private var showsBannerPlaceholder: Bool {
        feed.banner.isEmpty && feed.isLoading && settings.homeSections.contains(.trending)
    }

    var body: some View {
        QuietScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 32) {
                if !feed.banner.isEmpty {
                    HomeBanner(media: feed.banner)
                } else if showsBannerPlaceholder {
                    HomeBannerPlaceholder()
                }
                ForEach(settings.homeSections) { section in
                    row(section)
                }
                if feed.isLoading && feed.rows.isEmpty {
                    DelayedLoadingIndicator()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if feed.failed && feed.rows.values.allSatisfy(\.isEmpty) {
                    ContentUnavailableView("AniList can't be reached", systemImage: "wifi.slash",
                                           description: Text("Home will fill in once it answers again."))
                        .frame(maxWidth: .infinity, minHeight: 300)
                }
            }
            .padding(.bottom, AppConstants.Layout.contentPadding)
            .padding(.top, hasBannerSlot ? 0 : AppConstants.Layout.contentPadding)
        }
        // The banner reaches past the page's leading edge, under the sidebar.
        .scrollClipDisabled()
        .ignoresSafeArea(edges: hasBannerSlot ? .top : [])
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y > HomeBanner.height - AppConstants.Layout.toolbarHeight
        } action: { _, past in
            isPastBanner = past
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .navigationTitle("Home")
        .toolbar(removing: isToolbarOverBanner ? .title : nil)
        .toolbarBackgroundVisibility(isToolbarOverBanner ? .hidden : .automatic, for: .windowToolbar)
        .task(id: HomeReloadKey(server: appState.serverID, isOffline: reachability.isOffline,
                                revision: appState.watchStateRevision, sections: settings.homeSections,
                                refresh: navigation.refreshToken)) {
            let policy: CachePolicy = navigation.refreshToken != seenRefresh ? .refresh : .fresh
            seenRefresh = navigation.refreshToken
            await feed.reload(server: appState.server, sections: settings.homeSections, policy: policy)
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            // The catalog patched its kept lists; Next Up and Continue Watching read them again.
            feed.applyKeptLists()
            Task { await feed.reload(server: appState.server, sections: settings.homeSections) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .episodeDataChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            Task { await feed.reloadEpisodeRows(server: appState.server) }
        }
        .onChange(of: isPageCovered) { _, covered in
            // Back from an anime's page, which has just fetched its episodes' titles and pictures.
            guard !covered else { return }
            Task { await feed.reloadEpisodeRows(server: appState.server) }
        }
    }

    @ViewBuilder
    private func row(_ section: HomeSection) -> some View {
        switch section {
        case .continueWatching:
            if !feed.continueWatching.isEmpty {
                HomeRow(title: section.title) {
                    ForEach(feed.continueWatching) { item in
                        MediaResumeCard(item: item) { PlaybackManager.shared.startPlayback(item: item) }
                            onSelect: { appState.showDetail(for: item) }
                    }
                }
            }
        case .nextUp:
            if !feed.nextUp.isEmpty {
                HomeRow(title: section.title) {
                    ForEach(feed.nextUp) { item in
                        MediaResumeCard(item: item) { PlaybackManager.shared.startPlayback(item: item) }
                            onSelect: { appState.showDetail(for: item) }
                    }
                }
            }
        default:
            if let media = feed.rows[section], !media.isEmpty {
                HomeRow(title: section.title, onShowAll: showAll(section)) {
                    ForEach(media) { AnimePosterCard(media: $0) }
                }
            }
        }
    }

    private func showAll(_ section: HomeSection) -> (() -> Void)? {
        let navigation = BocchiNavigation.shared
        switch section {
        case .watching: return { navigation.open(.watchlist(.current)) }
        case .planning: return { navigation.open(.watchlist(.planning)) }
        case .recentlyCompleted: return { navigation.open(.watchlist(.completed)) }
        case .thisSeason:
            let now = AnimeSeason.current()
            return { navigation.open(.search) { navigation.searchText = ""; navigation.searchFilters = SearchFilters(season: now.season, year: now.year) } }
        case .nextSeason:
            let next = AnimeSeason.next()
            return { navigation.open(.search) { navigation.searchText = ""; navigation.searchFilters = SearchFilters(season: next.season, year: next.year) } }
        case .trending:
            return { navigation.open(.search) { navigation.searchText = ""; navigation.searchFilters = SearchFilters(sort: "TRENDING_DESC") } }
        case .airingNow:
            return { navigation.open(.search) { navigation.searchText = ""; navigation.searchFilters = SearchFilters(status: "RELEASING") } }
        case .popular:
            return { navigation.open(.search) { navigation.searchText = ""; navigation.searchFilters = SearchFilters() } }
        default: return nil
        }
    }
}

private struct HomeReloadKey: Equatable {
    var server: ObjectIdentifier?
    var isOffline: Bool
    var revision: Int
    var sections: [HomeSection]
    var refresh: Int
}

/// Large banners of trending anime, turning every few seconds.
struct HomeBanner: View {
    let media: [ALMedia]
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var appState = AppState.shared
    @Environment(\.isPageCovered) private var isPageCovered
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.pageLeadingSafeArea) private var leadingSafeArea
    @State private var index = 0
    @State private var isScrolledIntoView = true
    /// The picture shown, which stays until the next one is loaded.
    @State private var picture: CGImage?

    /// How long each anime shows.
    private static let interval: Duration = .seconds(8)
    static let height: CGFloat = 400
    /// Pixels wide: the banner spans the window.
    private static let pictureWidth = 1920

    /// Only while someone can see it: not under an anime's page or the player, scrolled into view,
    /// the app in front.
    private var isRotating: Bool {
        media.count > 1 && !isPageCovered && !appState.isPresentingPlayer && isScrolledIntoView && scenePhase == .active
    }

    var body: some View {
        let current = media[min(index, media.count - 1)]
        ZStack(alignment: .bottomLeading) {
            // The picture crossfades in Core Animation (`CrossfadeImage`), not as a SwiftUI
            // animation: SwiftUI would redraw the banner on the main thread on every frame of the
            // fade, and AppKit would work out the window's regions again each time, about 0.3 s of
            // main thread per change. In an overlay, so the picture never widens the page.
            (Color(hex: current.coverImage?.color) ?? .black)
                .frame(height: Self.height)
                .frame(maxWidth: .infinity)
                .overlay { CrossfadeImage(image: picture) }
                .clipped()
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                }
                // The picture runs on under the sidebar, which is see-through, as on an anime's page;
                // the text stays clear of it.
                .padding(.leading, -leadingSafeArea)

            VStack(alignment: .leading, spacing: 8) {
                Text(current.title.display(settings.titleLanguage))
                    .font(.largeTitle.bold())
                    .lineLimit(2)
                Text([AniListMapper.formatLabel(current.format), current.seasonYear.map(String.init),
                      current.episodes.map { "\($0) episodes" }, current.genres?.prefix(3).joined(separator: ", ")]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.8))
                if let overview = current.plainDescription {
                    Text(overview)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                        .frame(maxWidth: 640, alignment: .leading)
                }
                HStack {
                    Button { BocchiNavigation.shared.show(current) } label: {
                        Label("View", systemImage: "info.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Spacer()
                    HStack(spacing: 0) {
                        ForEach(Array(media.enumerated()), id: \.element.id) { i, anime in
                            Button { index = i } label: {
                                Circle().fill(.white.opacity(i == index ? 0.9 : 0.35)).frame(width: 7, height: 7)
                                    // Easier to hit than the dot is to see.
                                    .padding(4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(anime.title.display(settings.titleLanguage))
                            .accessibilityLabel(anime.title.display(settings.titleLanguage))
                            .accessibilityAddTraits(i == index ? .isSelected : [])
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(AppConstants.Layout.contentPadding)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .onChange(of: media.map(\.id)) { old, new in
            // The feed's answer replaced the kept list: stay on the anime shown.
            let shown = old.indices.contains(index) ? old[index] : nil
            index = shown.flatMap { new.firstIndex(of: $0) } ?? 0
        }
        .task(id: current.id) {
            // The new picture replaces the old one once it's in, so the fade is picture to picture.
            // Not kept in memory: a TMDB backdrop decodes to about 8 MB, and the banners in turn would fill
            // the image cache. Each comes back from disk, decoded off the main thread, when its turn comes.
            var showing: String?
            // The picture it showed last time, from disk at once, rather than after TMDB is asked again.
            if let remembered = HomeBannerPictures.url(for: current.id),
               let request = AnimeArtwork.request(id: current.id, kind: "banner", url: remembered, width: Self.pictureWidth),
               let loaded = await ImageStore.shared.image(for: request, keepingInMemory: false) {
                guard !Task.isCancelled else { return }
                picture = loaded
                showing = remembered
            }
            // TMDB's backdrop where it has one (the feed fetched it ahead), else AniList's banner. A
            // remembered picture stays when TMDB doesn't answer in time.
            let tmdb = await TMDBMetadata.backdrop(for: current)
            guard !Task.isCancelled else { return }
            let resolved = tmdb.flatMap { TMDBImage.url(token: $0, pixelWidth: Self.pictureWidth)?.absoluteString }
            guard let url = resolved ?? (showing == nil ? current.bannerImage : nil), url != showing else { return }
            guard let request = AnimeArtwork.request(id: current.id, kind: "banner", url: url, width: Self.pictureWidth) else {
                if showing == nil { picture = nil }
                return
            }
            if let loaded = await ImageStore.shared.image(for: request, keepingInMemory: false), !Task.isCancelled {
                picture = loaded
                HomeBannerPictures.remember(url, for: current.id)
            }
        }
        .onScrollVisibilityChange(threshold: 0.3) { isScrolledIntoView = $0 }
        .task(id: isRotating) {
            guard isRotating else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                guard !Task.isCancelled else { return }
                index = (index + 1) % media.count
            }
        }
    }
}

/// A picture filling its frame, cropped, that fades to the next one in Core Animation: the render
/// server runs the fade, so it costs the main thread nothing per frame. Not clickable.
private struct CrossfadeImage: NSViewRepresentable {
    let image: CGImage?

    func makeNSView(context: Context) -> LayerView { LayerView() }

    func updateNSView(_ view: LayerView, context: Context) { view.show(image) }

    final class LayerView: NSView {
        private var shown: CGImage?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.contentsGravity = .resizeAspectFill
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func show(_ image: CGImage?) {
            guard image !== shown, let layer else { return }
            if image != nil {
                // Picture to picture, or in from the banner's color for the first one.
                let fade = CATransition()
                fade.type = .fade
                fade.duration = shown == nil ? 0.3 : 0.6
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(fade, forKey: "crossfade")
            }
            layer.contents = image
            shown = image
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The banner's place while its anime load for the first time (nothing kept yet): a dark slot the
/// banner's size with the shape of its text, and a sheen passing over it.
private struct HomeBannerPlaceholder: View {
    @Environment(\.pageLeadingSafeArea) private var leadingSafeArea
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(white: 0.17), Color(white: 0.09)], startPoint: .top, endPoint: .bottom)
                .overlay { if !reduceMotion { Sheen() } }
                .padding(.leading, -leadingSafeArea)

            VStack(alignment: .leading, spacing: 12) {
                bar(width: 440, height: 30)
                bar(width: 280, height: 13)
                VStack(alignment: .leading, spacing: 6) {
                    bar(width: 620, height: 13)
                    bar(width: 520, height: 13)
                }
                bar(width: 76, height: 24, radius: 6)
            }
            .padding(AppConstants.Layout.contentPadding)
        }
        .frame(height: HomeBanner.height)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("Loading")
    }

    private func bar(width: CGFloat, height: CGFloat, radius: CGFloat = 4) -> some View {
        RoundedRectangle(cornerRadius: radius).fill(.white.opacity(0.1)).frame(width: width, height: height)
    }
}

/// A soft band of light sweeping across, run by Core Animation (as `CrossfadeImage`'s fade): SwiftUI
/// would redraw on the main thread every frame.
private struct Sheen: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerView { LayerView() }

    func updateNSView(_ view: LayerView, context: Context) {}

    final class LayerView: NSView {
        private let band = CAGradientLayer()
        private static let start: [NSNumber] = [-0.4, -0.2, 0]
        private static let end: [NSNumber] = [1, 1.2, 1.4]

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            band.colors = [0, 0.05, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.locations = Self.start
            layer?.addSublayer(band)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.frame = bounds
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, band.animation(forKey: "sweep") == nil else { return }
            let sweep = CABasicAnimation(keyPath: "locations")
            sweep.fromValue = Self.start
            sweep.toValue = Self.end
            sweep.duration = 1.8
            sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sweep.repeatCount = .infinity
            band.add(sweep, forKey: "sweep")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Which picture each banner anime showed last (TMDB's backdrop or AniList's banner), so a launch
/// shows it from disk at once instead of after TMDB is asked again which backdrop it has. Cleared
/// with the rest of the cache (`BocchiCache.clear`).
nonisolated enum HomeBannerPictures {
    private struct Entry: Codable {
        var id: Int
        var url: String
    }

    /// Most recent last.
    private static let entries = OSAllocatedUnfairLock<[Entry]?>(initialState: nil)
    private static let limit = 50

    static var file: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("HomeBanner.json")
    }

    static func url(for id: Int) -> String? {
        entries.withLock { state in
            if state == nil { state = read() }
            return state?.last { $0.id == id }?.url
        }
    }

    static func remember(_ url: String, for id: Int) {
        let changed: [Entry]? = entries.withLock { state in
            var list = state ?? read()
            if list.last(where: { $0.id == id })?.url == url {
                state = list
                return nil
            }
            list.removeAll { $0.id == id }
            list.append(Entry(id: id, url: url))
            list = Array(list.suffix(limit))
            state = list
            return list
        }
        if let changed, let file, let data = try? JSONEncoder().encode(changed) { try? data.write(to: file, options: .atomic) }
    }

    static func forget() {
        entries.withLock { $0 = [] }
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private static func read() -> [Entry] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
}
