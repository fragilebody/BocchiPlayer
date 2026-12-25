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
import KitaCore

struct AnimeHomeView: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var reachability = ServerReachability.shared
    @ObservedObject private var feed = AnimeHomeFeed.shared
    @ObservedObject private var navigation = BocchiNavigation.shared
    @Environment(\.isPageCovered) private var isPageCovered
    @State private var bannerHeight = HomeBanner.minHeight
    @State private var seenRefresh = BocchiNavigation.shared.refreshToken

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
            // Not lazy: a lazy stack built a whole row of cards in the frame it came into view, which
            // dropped frames. There are about ten rows, and each builds only the cards in view.
            VStack(alignment: .leading, spacing: 32) {
                if !feed.banner.isEmpty {
                    HomeBanner(media: feed.banner, height: bannerHeight)
                } else if showsBannerPlaceholder {
                    HomeBannerPlaceholder(height: bannerHeight)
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
        .onGeometryChange(for: CGFloat.self) { HomeBanner.height(in: $0.size.height) } action: { bannerHeight = $0 }
        // The banner reaches past the page's leading edge, under the sidebar.
        .scrollClipDisabled()
        .ignoresSafeArea(edges: hasBannerSlot ? .top : [])
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .navigationTitle("Home")
        // The banner's picture and the rows run up behind the toolbar, which has only its buttons.
        .toolbar(removing: .title)
        .clearWindowToolbar()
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
            Task {
                await appState.pageSlide.untilSettled()
                await feed.reloadEpisodeRows(server: appState.server)
            }
        }
    }

    @ViewBuilder
    private func row(_ section: HomeSection) -> some View {
        switch section {
        case .continueWatching:
            if !feed.continueWatching.isEmpty {
                HomeShelf(title: section.title) {
                    ResumeRow(items: feed.continueWatching, onPlay: { PlaybackManager.shared.startPlayback(item: $0) },
                              onSelect: { appState.showDetail(for: $0) }, onRemove: { appState.clearResumePoint(of: $0) }, onHover: preload)
                }
            }
        case .nextUp:
            if !feed.nextUp.isEmpty {
                HomeShelf(title: section.title) {
                    ResumeRow(items: feed.nextUp, onPlay: { PlaybackManager.shared.startPlayback(item: $0) },
                              onSelect: { appState.showDetail(for: $0) }, onHover: preload)
                }
            }
        default:
            if let media = feed.rows[section], !media.isEmpty {
                HomeShelf(title: section.title, onShowAll: showAll(section)) { AnimePosterRow(media: media) }
            }
        }
    }

    private func preload(_ id: String, isOver: Bool) {
        if let page = AnimeID(id) { PagePreloader.shared.pointer(isOver: isOver, page) }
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

/// A titled row of cards.
private struct HomeShelf<Row: View>: View {
    let title: String
    var onShowAll: (() -> Void)?
    @ViewBuilder let row: Row

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HomeRowHeader(title: title, onShowAll: onShowAll)
            row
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
    let height: CGFloat
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var appState = AppState.shared
    @Environment(\.isPageCovered) private var isPageCovered
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.pageLeadingSafeArea) private var leadingSafeArea
    @State private var index = 0
    @State private var isScrolledIntoView = true
    /// The picture shown, which stays until the next one is loaded.
    @State private var picture: CGImage?
    @State private var anchor = CrossfadeImage.Anchor.right

    /// How long each anime shows.
    private static let interval: Duration = .seconds(8)
    static let minHeight: CGFloat = 400

    /// A little higher in a large window. The picture goes by it, not by the width (`CrossfadeImage.Anchor`).
    nonisolated static func height(in windowHeight: CGFloat) -> CGFloat {
        min(max(windowHeight * 0.4, 400), 600)
    }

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
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .overlay { CrossfadeImage(image: picture, anchor: anchor) }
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
        .frame(height: height)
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
                anchor = .forBackdrop(request.url, else: .right)
                showing = remembered
            }
            // The season's own or TMDB's backdrop where there is one (the feed fetched it ahead), else
            // AniList's banner. A remembered picture stays when they don't answer in time.
            let resolved = await TMDBMetadata.backdrop(for: current, pixelWidth: Self.pictureWidth)
            guard !Task.isCancelled else { return }
            guard let url = resolved ?? (showing == nil ? current.bannerImage : nil), url != showing else { return }
            guard let request = AnimeArtwork.request(id: current.id, kind: "banner", url: url, width: Self.pictureWidth) else {
                if showing == nil { picture = nil }
                return
            }
            if let loaded = await ImageStore.shared.image(for: request, keepingInMemory: false), !Task.isCancelled {
                picture = loaded
                anchor = .forBackdrop(request.url, else: .right)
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

/// The banner's place while its anime load for the first time (nothing kept yet): a dark slot the
/// banner's size with the shape of its text, and a sheen passing over it.
private struct HomeBannerPlaceholder: View {
    let height: CGFloat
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
        .frame(height: height)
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
