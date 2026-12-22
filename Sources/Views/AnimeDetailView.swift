//
//  AnimeDetailView.swift
//  BocchiPlayer
//
//  An anime's page. The top is KitaPlayer's detail page (KitaCore's hero, episode strip and
//  `ItemDetailModel`: play/resume, watched and favourite toggles, arrow keys through episodes);
//  below it, what AniList adds: the list editor, details, tags, related entries and recommendations.
//

import SwiftUI
import Combine
import KitaCore

struct AnimeDetailView: View {
    @StateObject private var model: ItemDetailModel
    @StateObject private var anime: AnimePageModel
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var reachability = ServerReachability.shared
    @ObservedObject private var navigation = BocchiNavigation.shared
    @State private var seenRefresh = BocchiNavigation.shared.refreshToken
    @Environment(\.isPageCovered) private var isCovered
    /// The hero's height, from the page's. Kept here rather than read through a GeometryReader around
    /// the page: that redrew the whole page on every frame of a window resize, though the clamped
    /// height often doesn't change.
    @State private var heroHeight = AppConstants.Layout.detailHeroMinHeight
    /// The cast, details and related anime, below what is seen first: added once the page has slid in, as
    /// building them held that up. There at once on a page that doesn't slide (after the player).
    @State private var showsRest = AppState.shared.pageSlide.isSettled
    /// Scrolled far enough that the page's text would run into the title bar's: the bar then has a background.
    @State private var isScrolled = false

    init(route: DetailRoute) {
        _model = StateObject(wrappedValue: ItemDetailModel(route: route, marking: ListEdits.shared.markingHooks))
        _anime = StateObject(wrappedValue: AnimePageModel(mediaId: AnimeID(route.itemId)?.mediaId))
    }

    var body: some View {
        Group {
            if model.item != nil {
                QuietScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 30) {
                        DetailHeroView(model: model, height: heroHeight, tint: Color(hex: anime.media?.coverImage?.color) ?? .gray)

                        if let media = anime.media {
                            AnimeActionBar(media: media, model: model)
                                .padding(.horizontal, AppConstants.Layout.detailPadding)
                        }

                        if model.isSeries, !model.episodes.isEmpty {
                            EpisodeSection(model: model)
                        } else if model.isSeries, let media = anime.media, media.playableEpisodeCount == 0 {
                            NotYetAiredNote(media: media)
                                .padding(.horizontal, AppConstants.Layout.detailPadding)
                        }

                        if showsRest, let people = model.item?.people, !people.isEmpty {
                            CastRow(people: people)
                        }

                        if showsRest, let media = anime.media {
                            AnimeInfoSection(media: media)
                                .padding(.horizontal, AppConstants.Layout.detailPadding)
                            if !anime.relations.isEmpty {
                                SummaryRow(title: "Related", entries: anime.relations.map {
                                    .init(summary: $0.node, caption: Self.relationLabel($0.relationType))
                                })
                            }
                            if !anime.recommendations.isEmpty {
                                SummaryRow(title: "Recommended", entries: anime.recommendations.map { .init(summary: $0, caption: nil) })
                            }
                        }
                    }
                    .padding(.bottom, AppConstants.Layout.detailPadding)
                }
                .scrollClipDisabled()
                .onScrollGeometryChange(for: Bool.self) { scroll in
                    // The hero keeps its top 120 points free of text.
                    scroll.contentOffset.y + scroll.contentInsets.top > 60
                } action: { _, scrolled in
                    withAnimation(.easeInOut(duration: AppConstants.Animation.fast)) { isScrolled = scrolled }
                }
                .ignoresSafeArea(edges: .top)
                .background { episodeArrowKeys }
            } else if model.loadFailed {
                ContentUnavailableView {
                    Label(model.isUnavailableOffline ? "Not available offline" : "Couldn't load this anime",
                          systemImage: model.isUnavailableOffline ? "wifi.slash" : "exclamationmark.triangle")
                } actions: {
                    Button("Try Again") { Task { await model.load() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DelayedLoadingIndicator().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            Self.heroHeight(in: proxy.size.height)
        } action: { height in
            heroHeight = height
        }
        .background(DetailStyle.background.ignoresSafeArea())
        // The page's own rather than the toolbar's, which stays hidden while Home under it hides its.
        .overlay(alignment: .top) {
            Color.clear.frame(height: 0)
                .background(.bar, ignoresSafeAreaEdges: .top)
                .opacity(isScrolled ? 1 : 0)
                .allowsHitTesting(false)
        }
        .environment(\.offersDownloads, false)
        .environment(\.offersEpisodeFavorites, false)
        .navigationTitle(model.item?.title ?? "")
        // Its own below: the window's can't fade in, or be white over the artwork.
        .toolbar(removing: .title)
        .toolbar {
            if !isCovered, let title = model.item?.title {
                ToolbarItem(placement: .navigation) {
                    TitleBarName(title: title, isOverArtwork: !isScrolled, slide: appState.pageSlide)
                }
                .hideSharedToolbarBackground()
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onChange(of: model.isFilled, initial: true) { _, isFilled in
            if isFilled, !isCovered { appState.pageSlide.ready() }
        }
        .task {
            await appState.pageSlide.untilSettled()
            showsRest = true
        }
        .task(id: "\(reachability.isOffline)-\(navigation.refreshToken)") {
            if navigation.refreshToken != seenRefresh {
                // View ▸ Refresh: AniList first, so the episodes below are built from its answer.
                seenRefresh = navigation.refreshToken
                await anime.load(policy: .refresh)
                await model.load()
                if let media = anime.media { await AnimeServer.renewDetails(of: media) }
                await model.load()
                return
            }
            async let page: Void = model.load()
            async let extra: Void = anime.load()
            _ = await (page, extra)
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged)) { note in
            guard let id = note.object as? Int, id == anime.mediaId else { return }
            anime.refreshFromCatalog()
            Task { await model.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeDataChanged)) { note in
            guard let id = note.object as? Int, id == anime.mediaId else { return }
            Task { await model.load() }
        }
    }

    @ViewBuilder private var episodeArrowKeys: some View {
        if model.isSeries, !model.episodes.isEmpty, !isCovered, !appState.isPresentingPlayer {
            ZStack {
                Button("Previous Episode") { model.selectAdjacentEpisode(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next Episode") { model.selectAdjacentEpisode(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            }
            .buttonStyle(.plain)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    nonisolated private static func heroHeight(in windowHeight: CGFloat) -> CGFloat {
        let layout = AppConstants.Layout.self
        return min(max(windowHeight * layout.detailHeroHeightFraction, layout.detailHeroMinHeight), layout.detailHeroMaxHeight)
    }

    static func relationLabel(_ type: String?) -> String? {
        guard let type else { return nil }
        return type.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

/// The anime's name in the title bar, next to the Back button. It fades in as the page slides into place
/// under it: late, as the leading edge is the last the page covers.
private struct TitleBarName: View {
    let title: String
    let isOverArtwork: Bool
    let slide: PageSlide
    @State private var isShown = false

    var body: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .foregroundStyle(isOverArtwork ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .shadow(color: .black.opacity(isOverArtwork ? 0.6 : 0), radius: 3)
            .lineLimit(1)
            .truncationMode(.middle)
            // On top of the toolbar's own few points between items.
            .padding(.leading, 8)
            .opacity(isShown ? 1 : 0)
            .onChange(of: slide.incoming == nil, initial: true) { _, isArriving in
                guard isArriving else { return }
                withAnimation(.easeInOut(duration: 0.35).delay(AppConstants.Animation.pageSlide * 0.6)) { isShown = true }
            }
    }
}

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

/// List status, progress and score, and where to play from.
struct AnimeActionBar: View {
    let media: ALMedia
    @ObservedObject var model: ItemDetailModel
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var streams = StreamProviderStore.shared

    private var isGuest: Bool { _ = settings.session; return AppState.shared.isBrowsingAsGuest }

    var body: some View {
        HStack(spacing: 12) {
            if !isGuest {
                Menu {
                    ListStatusPicker(media: media)
                    if media.mediaListEntry != nil {
                        Divider()
                        Button("Remove from List…", role: .destructive) { ListActions.confirmRemoval(media) }
                    }
                } label: {
                    Label(media.mediaListEntry?.status?.label ?? "Add to List",
                          systemImage: media.mediaListEntry?.status?.systemImage ?? "plus")
                }
                .fixedSize()

                if let entry = media.mediaListEntry, !media.isMovie {
                    Text("Progress \(entry.progress ?? 0)/\(media.episodes.map(String.init) ?? "?")")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                RatingButton(media: media)
            }
            Spacer()
            sources
        }
        .controlSize(.large)
    }

    /// Picking where the video comes from, instead of the best match Play takes by itself.
    private var sources: some View {
        Menu {
            Button("Choose Torrent…") {
                TorrentPickerPresenter.shared.choose(media: media, episode: model.selectedEpisode?.episodeNumber ?? 1)
            }
            .help(media.isMovie ? "Pick which torrent to play" : "Pick which torrent to play for the selected episode")
            Button("Choose Stream…") {
                StreamPickerPresenter.shared.choose(media: media, episode: model.selectedEpisode?.episodeNumber ?? 1)
            }
            .help(streams.enabledStreamingProviders.isEmpty
                  ? "Add a streaming provider in Settings ▸ Sources to stream episodes online"
                  : "Pick which online stream (provider, server and quality) to play")
            .disabled(streams.enabledStreamingProviders.isEmpty)
            Divider()
            Button("Keep on Disk…") { KeepOnDisk.start(media) }
                .help(media.isMovie
                      ? "Pick a torrent to download in full and keep in Library"
                      : "Pick a torrent (prefers season batches) to download in full and keep in Library")
        } label: {
            Label("Sources", systemImage: "square.stack.3d.down.right")
        }
        .fixedSize()
        .help("Choose a torrent or stream, or keep this on disk")
        .disabled(media.playableEpisodeCount == 0)
    }
}

/// Low-key inline AniList rating trigger (no pill at rest) that opens a minimal rating popover.
private struct RatingButton: View {
    let media: ALMedia
    @Environment(\.scoreFormat) private var scoreFormat
    @State private var isPresented = false
    @State private var isHovered = false

    private var currentScore: Double { media.mediaListEntry?.score ?? 0 }

    var body: some View {
        Button { isPresented = true } label: {
            Group {
                if currentScore > 0 {
                    UserRatingBadge(score: currentScore, format: scoreFormat, compact: false)
                } else {
                    Label("Rate", systemImage: "star")
                        .foregroundStyle(isHovered || isPresented ? .primary : .secondary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.quaternary.opacity(isHovered || isPresented ? 1 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(currentScore > 0 ? "Edit your rating" : "Rate this anime")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            RatingPopover(media: media, scoreFormat: scoreFormat, isPresented: $isPresented)
        }
    }
}

/// Minimal popover for editing or clearing an AniList score in the user's chosen `ALScoreFormat`.
private struct RatingPopover: View {
    let media: ALMedia
    let scoreFormat: ALScoreFormat
    @Binding var isPresented: Bool
    @State private var draft: Double
    @State private var lastCommitted: Double
    @State private var hoveredLevel: Int?

    init(media: ALMedia, scoreFormat: ALScoreFormat, isPresented: Binding<Bool>) {
        self.media = media
        self.scoreFormat = scoreFormat
        _isPresented = isPresented
        let initial = scoreFormat.normalized(media.mediaListEntry?.score ?? 0)
        _draft = State(initialValue: initial)
        _lastCommitted = State(initialValue: initial)
    }

    private var displayedScore: Double {
        if !scoreFormat.isSlider, let hoveredLevel { return Double(hoveredLevel) }
        return draft
    }

    private var snappedDraft: Binding<Double> {
        Binding(
            get: { draft },
            set: { draft = scoreFormat.normalized($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Your Rating")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if displayedScore > 0 {
                    UserRatingBadge(score: displayedScore, format: scoreFormat, compact: false)
                        .font(.subheadline.weight(.semibold))
                } else {
                    Text("Not Rated")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            switch scoreFormat {
            case .point100, .point10Decimal, .point10:
                sliderPicker
            case .point5:
                fiveStarPicker
            case .point3:
                threeSmileyPicker
            }

            if lastCommitted > 0 {
                Button("Clear Rating") {
                    draft = 0
                    commit(0, dismiss: true)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 224)
        .controlSize(.regular)
        .onDisappear {
            if scoreFormat.isSlider { commit(draft, dismiss: false) }
        }
    }

    private var sliderPicker: some View {
        VStack(spacing: 4) {
            Slider(value: snappedDraft, in: 0...scoreFormat.maxValue, step: scoreFormat.step) { editing in
                if !editing { commit(draft, dismiss: false) }
            }
            HStack {
                Text("0")
                Spacer()
                Text("\(Int(scoreFormat.maxValue))")
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    private var fiveStarPicker: some View {
        let filled = hoveredLevel ?? Int(draft.rounded())
        return HStack(spacing: 8) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    draft = Double(star)
                    commit(Double(star), dismiss: true)
                } label: {
                    Image(systemName: star <= filled ? "star.fill" : "star")
                        .font(.title2)
                        .foregroundStyle(star <= filled ? .yellow : .secondary)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .onHover { isOver in
                    if isOver { hoveredLevel = star } else if hoveredLevel == star { hoveredLevel = nil }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var threeSmileyPicker: some View {
        let labels = [1: "Disliked", 2: "Neutral", 3: "Liked"]
        let selected = Int(draft.rounded())
        return HStack(spacing: 12) {
            ForEach(1...3, id: \.self) { level in
                let active = hoveredLevel == level || (hoveredLevel == nil && selected == level)
                Button {
                    draft = Double(level)
                    commit(Double(level), dismiss: true)
                } label: {
                    SmileyRatingIcon(level: level, size: 24)
                        .foregroundStyle(active ? .yellow : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(active ? Color.yellow.opacity(0.14) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(labels[level] ?? "")
                .onHover { isOver in
                    if isOver { hoveredLevel = level } else if hoveredLevel == level { hoveredLevel = nil }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func commit(_ score: Double, dismiss: Bool) {
        let normalized = scoreFormat.normalized(score)
        if dismiss { isPresented = false }
        guard normalized != lastCommitted else { return }
        lastCommitted = normalized
        ListActions.setScore(normalized, format: scoreFormat, for: media)
    }
}

/// Facts in a grid, then genres and tags.
struct AnimeInfoSection: View {
    let media: ALMedia
    @ObservedObject private var settings = BocchiSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Details").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                ForEach(facts, id: \.0) { label, value in
                    GridRow {
                        Text(label).foregroundStyle(.secondary)
                        Text(value).textSelection(.enabled)
                    }
                }
            }
            .font(.callout)

            if let genres = media.genres, !genres.isEmpty {
                FlowTags(tags: genres) { BocchiNavigation.shared.search(genre: $0) }
            }
            let tags = (media.tags ?? []).filter { !settings.hideSpoilerTags || ($0.isMediaSpoiler != true && $0.isGeneralSpoiler != true) }
            if !tags.isEmpty {
                FlowTags(tags: tags.prefix(16).map(\.name), style: .secondary, onTap: nil)
            }
        }
    }

    private var facts: [(String, String)] {
        var out: [(String, String)] = []
        if let format = AniListMapper.formatLabel(media.format) { out.append(("Format", format)) }
        if let episodes = media.episodes { out.append(("Episodes", "\(episodes)" + (media.duration.map { " · \($0) min" } ?? ""))) }
        if let status = AniListMapper.statusLabel(media.status) { out.append(("Status", status)) }
        if let next = media.nextAiringEpisode, let at = next.airingAt {
            let date = Date(timeIntervalSince1970: TimeInterval(at))
            out.append(("Next Episode", "Episode \(next.episode), \(date.formatted(date: .abbreviated, time: .shortened))"))
        }
        if let season = media.season, let year = media.seasonYear { out.append(("Season", "\(AnimeSeason.label(season)) \(year)")) }
        if let studios = media.studios?.nodes, !studios.isEmpty { out.append(("Studio", studios.map(\.name).joined(separator: ", "))) }
        if let source = media.source { out.append(("Source", source.replacingOccurrences(of: "_", with: " ").capitalized)) }
        if let score = media.averageScore { out.append(("Score", "\(score)%")) }
        let other = [media.title.romaji, media.title.english, media.title.native].compactMap { $0 }
            .filter { $0 != media.title.display(settings.titleLanguage) }
        if !other.isEmpty { out.append(("Also Known As", other.joined(separator: "\n"))) }
        return out
    }
}

struct FlowTags: View {
    enum Style { case primary, secondary }
    let tags: [String]
    var style: Style = .primary
    let onTap: ((String) -> Void)?

    init(tags: [String], style: Style = .primary, onTap: ((String) -> Void)?) {
        self.tags = tags
        self.style = style
        self.onTap = onTap
    }

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                Button { onTap?(tag) } label: {
                    Text(tag)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.quaternary.opacity(style == .primary ? 1 : 0.5), in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(onTap == nil)
            }
        }
    }
}

/// Wraps its children onto as many lines as they need.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: width.isFinite ? width : x, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// A titled row of related or recommended entries.
private struct SummaryRow: View {
    struct Entry: Identifiable {
        let summary: ALMediaSummary
        let caption: String?
        var id: Int { summary.id }
    }

    let title: String
    let entries: [Entry]
    @Environment(\.titleLanguage) private var titleLanguage

    private static let cover = CGSize(width: 130, height: 195)
    /// Between the cover and the text, and between the lines of the text.
    private static let gap: CGFloat = 6

    /// Every card is as tall as the one with the longest title.
    private var metrics: CardRowMetrics {
        let cover = Self.cover, gap = Self.gap
        let smallLine = RowText.height(["A"], .caption2, width: cover.width, lines: 1)
        let title = RowText.height(entries.map(name), .caption1, weight: .medium, width: cover.width, lines: 2)
        let hasCaption = entries.contains { $0.caption != nil }
        let text = (hasCaption ? smallLine + gap : 0) + title + gap + smallLine
        return CardRowMetrics(card: CGSize(width: cover.width, height: cover.height + gap + text),
                              picture: CGRect(origin: .zero, size: cover),
                              caption: CGRect(x: 0, y: cover.height + gap, width: cover.width, height: text),
                              sideInset: AppConstants.Layout.detailPadding)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold()).padding(.horizontal, AppConstants.Layout.detailPadding)
            CardRow(cards: entries.map(card), metrics: metrics, onSelect: { id in
                if let id = Int(id) { BocchiNavigation.shared.show(mediaId: id) }
            })
        }
    }

    private func name(_ entry: Entry) -> String { entry.summary.title?.display(titleLanguage) ?? "" }

    private func card(_ entry: Entry) -> RowCard {
        let summary = entry.summary, name = name(entry), caption = entry.caption
        let detail = [AniListMapper.formatLabel(summary.format), summary.seasonYear.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        return RowCard(id: String(summary.id), picture: AnimeArtwork.request(id: summary.id, kind: "cover", url: summary.coverImage?.best),
                       symbol: "", fill: Color(hex: summary.coverImage?.color).map { NSColor($0) }, title: name,
                       caption: CardPart("summary \(caption ?? "")\n\(name)\n\(detail)") {
                           VStack(alignment: .leading, spacing: Self.gap) {
                               if let caption { Text(caption).font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor) }
                               Text(name).font(.caption.weight(.medium)).lineLimit(2)
                               Text(detail).font(.caption2).foregroundStyle(.secondary)
                           }
                       },
                       label: [caption, name, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

struct NotYetAiredNote: View {
    let media: ALMedia

    var body: some View {
        Label {
            if let next = media.nextAiringEpisode, let at = next.airingAt {
                Text("Episode \(next.episode) airs \(Date(timeIntervalSince1970: TimeInterval(at)).formatted(.relative(presentation: .named))).")
            } else {
                Text("Nothing has aired yet.")
            }
        } icon: {
            Image(systemName: "clock")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}
