//
//  TouchHomeBanner.swift
//  BocchiPlayer (iOS)
//
//  What is trending, across the top of Home: one anime at a time, turning by itself until it is touched.
//

import SwiftUI
import KitaCore

struct TouchHomeBanner: View {
    /// Empty while they load for the first time: the rows below stay where they are when they come.
    let media: [ALMedia]
    let height: CGFloat
    @ObservedObject private var appState = AppState.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Int?
    @State private var isInView = true
    /// Swiped by the user, who then decides which one stays.
    @State private var isTouched = false

    private static let interval: Duration = .seconds(8)

    /// The loop goes through the anime it began with, so others start it anew.
    private struct Turning: Equatable { var turns: Bool; var ids: [Int] }

    private var turns: Bool {
        media.count > 1 && isInView && !isTouched && !reduceMotion && scenePhase == .active
            && !appState.isPresentingPlayer && appState.detailPath.isEmpty
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(media) { media in
                    BannerPage(media: media)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $shown)
        .scrollIndicators(.hidden)
        // The box's shadow reaches past the bottom.
        .scrollClipDisabled()
        .frame(height: height)
        .modifier(ReachesSides())
        .background { if media.isEmpty { LinearGradient(colors: [.gray.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom) } }
        .overlay(alignment: .bottom) { PageDots(ids: media.map(\.id), shown: shown ?? media.first?.id) }
        .onScrollPhaseChange { _, phase in if phase == .interacting { isTouched = true } }
        .onScrollVisibilityChange(threshold: 0.3) { isInView = $0 }
        .onChange(of: media.map(\.id)) { _, ids in if let shown, !ids.contains(shown) { self.shown = ids.first } }
        .task(id: Turning(turns: turns, ids: media.map(\.id))) {
            while turns, (try? await Task.sleep(for: Self.interval)) != nil {
                let place = media.firstIndex { $0.id == shown } ?? 0
                withAnimation(.smooth(duration: 0.7)) { shown = media[(place + 1) % media.count].id }
            }
        }
    }
}

private extension View {
    /// TMDB took longer than the banner waits for it, and has answered now.
    func onLateDetails(of id: Int, perform action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .animeDataChanged)) { note in
            if note.object as? Int == id { action() }
        }
    }
}

private struct PageDots: View {
    let ids: [Int]
    let shown: Int?

    var body: some View {
        HStack(spacing: 7) {
            ForEach(ids, id: \.self) { id in
                Capsule().fill(.primary.opacity(id == shown ? 0.85 : 0.25)).frame(width: id == shown ? 20 : 7, height: 7)
            }
        }
        .animation(.smooth(duration: 0.3), value: shown)
        .accessibilityHidden(true)
    }
}

private struct BannerPage: View {
    let media: ALMedia

    var body: some View {
        Button { BocchiNavigation.shared.show(media) } label: {
            Color.clear
                .overlay { BannerPicture(media: media) }
                .clipped()
                // Into the page, whichever colour that has.
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0.6), .init(color: Color(.systemBackground), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottom) {
                    BannerDetails(media: media)
                        .frame(maxWidth: 560)
                        .padding(.horizontal, 16)
                        // The dots' place.
                        .padding(.bottom, 24)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// What the anime is, on glass over its picture: dark in light mode too, as most logos are white.
private struct BannerDetails: View {
    let media: ALMedia
    @Environment(\.titleLanguage) private var titleLanguage
    /// From TMDB; nil until it answered, or when it has none.
    @State private var logo: ArtworkRequest?
    @State private var overview: String?
    @State private var season: String?
    @State private var late = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                AnimeCover(media: media, width: 300)
                    .frame(width: 82, height: 123)
                    .clipShape(.rect(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    BannerTitle(title: media.title.display(titleLanguage), logo: logo)
                        .frame(height: 46, alignment: .bottomLeading)
                    Text(subtitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(overview ?? Self.oneParagraph(media.plainDescription) ?? "")
                        .font(.subheadline)
                        // Not the secondary style, which is too faint on this glass.
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2, reservesSpace: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                if let score = media.averageScore {
                    BannerChip { Image(systemName: "star.fill").imageScale(.small).foregroundStyle(.yellow).accessibilityLabel("Rating"); Text((Double(score) / 10).formatted(.number.precision(.fractionLength(1)))) }
                }
                ForEach(facts, id: \.self) { fact in BannerChip { Text(fact) } }
            }
            if let watched { BannerProgress(value: watched) }
        }
        .multilineTextAlignment(.leading)
        .padding(16)
        .glassEffect(.regular.tint(.black.opacity(0.45)), in: .rect(cornerRadius: 28))
        .environment(\.colorScheme, .dark)
        // Larger letters would leave nothing of the picture.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onLateDetails(of: media.id) { late += 1 }
        .task(id: [media.id, late]) {
            let details = await TMDBMetadata.details(for: media, mappings: AniZipClient.shared.kept(anilistId: media.id)?.mappings,
                                                     includesEpisodes: false, waitingAtMost: BocchiConstants.TMDB.wait)
            guard !Task.isCancelled else { return }
            season = media.isMovie ? nil : AniListMapper.seasonName(media, tmdb: details)
            overview = Self.oneParagraph(AniListMapper.overview(media, tmdb: details))
            logo = details?.logoToken.flatMap { TMDBImage.url(token: $0, pixelWidth: 500)?.absoluteString }
                .flatMap { AnimeArtwork.request(id: media.id, kind: "logo", url: $0, width: 800) }
        }
    }

    /// Which season it is, as the logo is the whole show's, with how far the user is in one they watch, or
    /// its genres.
    private var subtitle: String {
        [media.isMovie ? nil : season ?? AniListMapper.seasonName(media, tmdb: nil), progressOrGenres].compactMap { $0 }.joined(separator: " · ")
    }

    private var progressOrGenres: String? {
        if let entry = watching, let progress = entry.progress {
            return media.episodes.map { "Episode \(min(progress + 1, $0)) of \($0)" } ?? "Episode \(progress + 1)"
        }
        guard let genres = media.genres, !genres.isEmpty else { return nil }
        return genres.prefix(3).joined(separator: ", ")
    }

    private var facts: [String] {
        let episodes = media.isMovie ? media.duration.map { "\($0) min" } : media.episodes.map { "\($0) ep" }
        return [AniListMapper.formatLabel(media.format), media.seasonYear.map(String.init),
                AnimePosterCard.airingLabel(media.nextAiringEpisode, now: Date()) ?? episodes].compactMap { $0 }
    }

    private var watching: ALListEntry? {
        guard !media.isMovie, let entry = media.mediaListEntry, entry.status == .current || entry.status == .repeating else { return nil }
        return entry
    }

    private var watched: Double? {
        guard let progress = watching?.progress, progress > 0, let episodes = media.episodes, episodes > 0 else { return nil }
        return min(Double(progress) / Double(episodes), 1)
    }

    private static func oneParagraph(_ text: String?) -> String? {
        text?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

private struct BannerTitle: View {
    let title: String
    let logo: ArtworkRequest?

    var body: some View {
        CachedImage(logo) { phase in
            if let image = phase.image {
                LogoImage(image, of: logo).frame(maxWidth: 200, maxHeight: 46, alignment: .leading).accessibilityLabel(title)
            } else {
                Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.85)
            }
        }
        .id(logo)
    }
}

private struct BannerChip<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 4) { content }
            .font(.footnote.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(.white.opacity(0.14), in: .capsule)
    }
}

private struct BannerProgress: View {
    let value: Double

    var body: some View {
        Capsule().fill(.white.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { bar in Capsule().fill(.white).frame(width: max(4, bar.size.width * value)) }
            }
            .frame(height: 4)
            .accessibilityLabel("\(Int(value * 100)) percent watched")
    }
}

/// A tall picture where the banner is higher than wide, else, or without one, the season's own or TMDB's backdrop,
/// or AniList's banner. The one it had last time comes from disk at once.
private struct BannerPicture: View {
    let media: ALMedia
    @State private var picture: Picture?
    /// Nil until it is laid out.
    @State private var isTall: Bool?
    @State private var late = 0

    private struct Picture { var image: CGImage; var isTall: Bool }
    private struct Wanted: Equatable { var id: Int; var isTall: Bool?; var late: Int }

    /// Its height fills the banner, so it is wider than the screen.
    private static let width = 1920

    var body: some View {
        (Color(hex: media.coverImage?.color) ?? Color(.secondarySystemBackground))
            // Tall ones have the faces at the top.
            .overlay(alignment: picture?.isTall == true ? .top : .center) {
                if let picture {
                    Image(decorative: picture.image, scale: 1).resizable().scaledToFill().transition(.opacity)
                }
            }
            .onGeometryChange(for: Bool.self) { TouchLayout.isTall($0.size) } action: { isTall = $0 }
            .onLateDetails(of: media.id) { late += 1 }
            .task(id: Wanted(id: media.id, isTall: isTall, late: late)) {
                guard let isTall else { return }
                if isTall, await loadTall() { return }
                if !Task.isCancelled { await loadWide() }
            }
            // About 8 MB each: only those near the screen.
            .onDisappear { picture = nil }
    }

    /// - Returns: Whether there is one.
    private func loadTall() async -> Bool {
        let remembered = HomeBannerPictures.url(for: media.id, isTall: true)
        var isThere = false
        if let remembered { isThere = await show(remembered, isTall: true) }
        guard !Task.isCancelled, let url = await TallPictures.shared.address(for: media), !(isThere && url == remembered),
              await show(url, isTall: true) else { return isThere }
        HomeBannerPictures.remember(url, for: media.id, isTall: true)
        return true
    }

    private func loadWide() async {
        var showing: String?
        if let remembered = HomeBannerPictures.url(for: media.id), await show(remembered, isTall: false) { showing = remembered }
        guard !Task.isCancelled else { return }
        for url in await HomeBannerPictures.choices(for: media, pixelWidth: Self.width, showing: showing) {
            guard await show(url, isTall: false) else { continue }
            return HomeBannerPictures.remember(url, for: media.id)
        }
    }

    private func show(_ url: String, isTall: Bool) async -> Bool {
        guard let request = isTall ? AnimeArtwork.tall(url, of: media.id)
                : AnimeArtwork.request(id: media.id, kind: "banner", url: url, width: Self.width),
              let loaded = await ImageStore.shared.image(for: request, keepingInMemory: false), !Task.isCancelled else { return false }
        withAnimation(.easeOut(duration: 0.3)) { picture = Picture(image: loaded, isTall: isTall) }
        return true
    }
}
