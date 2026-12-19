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
    @Environment(\.pageLeadingSafeArea) private var leadingSafeArea
    /// The hero's height, from the page's. Kept here rather than read through a GeometryReader around
    /// the page: that redrew the whole page on every frame of a window resize, though the clamped
    /// height often doesn't change.
    @State private var heroHeight = AppConstants.Layout.detailHeroMinHeight

    init(route: DetailRoute) {
        _model = StateObject(wrappedValue: ItemDetailModel(route: route))
        _anime = StateObject(wrappedValue: AnimePageModel(mediaId: AnimeID(route.itemId)?.mediaId))
    }

    var body: some View {
        Group {
            if model.item != nil {
                QuietScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 30) {
                        DetailHeroView(model: model, height: heroHeight)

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

                        if let people = model.item?.people, !people.isEmpty {
                            CastRow(people: people)
                        }

                        if let media = anime.media {
                            AnimeInfoSection(media: media)
                                .padding(.horizontal, AppConstants.Layout.detailPadding)
                            if !anime.relations.isEmpty {
                                DetailRow(title: "Related") {
                                    ForEach(anime.relations, id: \.node.id) { edge in
                                        SummaryCard(summary: edge.node, caption: Self.relationLabel(edge.relationType))
                                    }
                                }
                            }
                            if !anime.recommendations.isEmpty {
                                DetailRow(title: "Recommended") {
                                    ForEach(anime.recommendations) { SummaryCard(summary: $0, caption: nil) }
                                }
                            }
                        }
                    }
                    .padding(.bottom, AppConstants.Layout.detailPadding)
                }
                .scrollClipDisabled()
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
        .foregroundStyle(.white)
        .background(DetailStyle.background.padding(.leading, -leadingSafeArea).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .environment(\.offersDownloads, false)
        .environment(\.offersEpisodeFavorites, false)
        .navigationTitle(model.item?.title ?? "")
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            if !isCovered {
                ToolbarItem(placement: .navigation) {
                    Button { appState.closeDetail() } label: { Label("Back", systemImage: "chevron.backward") }
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back")
                }
            }
        }
        .task(id: "\(reachability.isOffline)-\(navigation.refreshToken)") {
            if navigation.refreshToken != seenRefresh {
                // View ▸ Refresh: AniList first, so the episodes below are built from its answer.
                seenRefresh = navigation.refreshToken
                await anime.load(policy: .refresh)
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

/// The AniList side of the page.
@MainActor
final class AnimePageModel: ObservableObject {
    let mediaId: Int?
    @Published private(set) var media: ALMedia? { didSet { derive() } }
    /// Worked out when `media` changes, not on each redraw of the page.
    @Published private(set) var relations: [ALRelationEdge] = []
    @Published private(set) var recommendations: [ALMediaSummary] = []

    init(mediaId: Int?) {
        self.mediaId = mediaId
        media = mediaId.flatMap { AnimeCatalog.shared.cached($0) }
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
        if let fresh = try? await AnimeCatalog.shared.media(mediaId, policy: policy) { media = fresh }
    }

    func refreshFromCatalog() {
        guard let mediaId else { return }
        media = AnimeCatalog.shared.cached(mediaId) ?? media
    }

    private static func relationOrder(_ type: String?) -> Int {
        ["PREQUEL", "SEQUEL", "PARENT", "SIDE_STORY", "ALTERNATIVE", "SPIN_OFF", "SUMMARY"].firstIndex(of: type ?? "") ?? 99
    }
}

/// List status, progress, score and the torrent picker.
struct AnimeActionBar: View {
    let media: ALMedia
    @ObservedObject var model: ItemDetailModel
    @ObservedObject private var settings = SettingsStore.shared

    private var isGuest: Bool { _ = settings.session; return AppState.shared.isBrowsingAsGuest }

    var body: some View {
        HStack(spacing: 12) {
            if !isGuest {
                Menu {
                    ForEach(ALListStatus.allCases, id: \.self) { status in
                        Button { ListActions.setStatus(status, for: media) } label: {
                            Label(status.label, systemImage: status.systemImage)
                        }
                    }
                    if media.mediaListEntry != nil {
                        Divider()
                        Button("Remove from List", role: .destructive) { ListActions.remove(media) }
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
                        .foregroundStyle(.white.opacity(0.75))
                }
                if let score = media.mediaListEntry?.score, score > 0 {
                    Label(String(format: "%.1f", score), systemImage: "star.fill")
                        .font(.callout)
                        .foregroundStyle(.yellow)
                }
            }
            Spacer()
            Button { KeepOnDisk.start(media) } label: {
                Label("Keep on Disk…", systemImage: "internaldrive")
            }
            .help(media.isMovie
                  ? "Pick a torrent to download in full and keep on disk in Library"
                  : "Pick a torrent (prefers season batches) to download in full and keep on disk in Library")
            .disabled(media.playableEpisodeCount == 0)
            Button {
                TorrentPickerPresenter.shared.choose(media: media, episode: model.selectedEpisode?.episodeNumber ?? 1)
            } label: {
                Label("Choose Torrent…", systemImage: "list.bullet.rectangle.portrait")
            }
            .help(media.isMovie
                  ? "Pick which torrent release to stream instead of auto-selecting the top match"
                  : "Pick which torrent release to stream for the selected episode instead of auto-selecting the top match")
            .disabled(media.playableEpisodeCount == 0)
        }
        .controlSize(.large)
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
                        Text(label).foregroundStyle(.white.opacity(0.55))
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
                        .background(.white.opacity(style == .primary ? 0.14 : 0.07), in: Capsule())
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

/// A titled row on the detail page.
struct DetailRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold()).padding(.horizontal, AppConstants.Layout.detailPadding)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) { content }
                    .padding(.horizontal, AppConstants.Layout.detailPadding)
                    .padding(.vertical, 4)
            }
            .dragToScroll()
        }
    }
}

/// A small card for a related or recommended entry.
struct SummaryCard: View {
    let summary: ALMediaSummary
    let caption: String?
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var isHovered = false

    var body: some View {
        Button { BocchiNavigation.shared.show(mediaId: summary.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                CachedImage(AnimeArtwork.request(id: summary.id, kind: "cover", url: summary.coverImage?.best)) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(2 / 3, contentMode: .fill)
                    } else {
                        Rectangle().fill(Color(hex: summary.coverImage?.color) ?? .white.opacity(0.1))
                    }
                }
                .frame(width: 130, height: 195)
                .clipped()
                .cornerRadius(AppConstants.Layout.cardCornerRadius)
                .hoverPop(isHovered)
                if let caption {
                    Text(caption).font(.caption2.weight(.semibold)).foregroundStyle(.tint)
                }
                Text(summary.title?.display(titleLanguage) ?? "")
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                Text([AniListMapper.formatLabel(summary.format), summary.seasonYear.map(String.init)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .frame(width: 130, alignment: .leading)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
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
        .foregroundStyle(.white.opacity(0.7))
    }
}
