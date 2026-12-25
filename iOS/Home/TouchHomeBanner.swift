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
        .frame(height: height)
        .background { if media.isEmpty { LinearGradient(colors: [.gray.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom) } }
        .overlay(alignment: .bottom) { PageDots(ids: media.map(\.id), shown: shown ?? media.first?.id) }
        .onScrollPhaseChange { _, phase in if phase == .interacting { isTouched = true } }
        .onScrollVisibilityChange(threshold: 0.3) { isInView = $0 }
        .task(id: turns) {
            while turns, (try? await Task.sleep(for: Self.interval)) != nil {
                let place = media.firstIndex { $0.id == shown } ?? 0
                withAnimation(.smooth(duration: 0.7)) { shown = media[(place + 1) % media.count].id }
            }
        }
    }
}

private struct PageDots: View {
    let ids: [Int]
    let shown: Int?

    var body: some View {
        HStack(spacing: 7) {
            ForEach(ids, id: \.self) { id in
                Circle().fill(.primary.opacity(id == shown ? 0.85 : 0.25)).frame(width: 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct BannerPage: View {
    let media: ALMedia
    @Environment(\.titleLanguage) private var titleLanguage

    var body: some View {
        Button { BocchiNavigation.shared.show(media) } label: {
            Color.clear
                .overlay { BannerPicture(media: media) }
                .clipped()
                // Into the page, whichever colour that has.
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: Color(.systemBackground).opacity(0.75), location: 0.75),
                                           .init(color: Color(.systemBackground), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 6) {
                        Text(media.title.display(titleLanguage))
                            .font(.title.bold())
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                        Text([AniListMapper.formatLabel(media.format), media.seasonYear.map(String.init),
                              media.genres?.prefix(3).joined(separator: ", ")].compactMap { $0 }.joined(separator: "  ·  "))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 24)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// TMDB's backdrop, or AniList's banner. The one it had last time comes from disk at once.
private struct BannerPicture: View {
    let media: ALMedia
    @State private var picture: CGImage?

    /// Its height fills the banner, so it is wider than the screen.
    private static let width = 1920

    var body: some View {
        (Color(hex: media.coverImage?.color) ?? Color(.secondarySystemBackground))
            .overlay {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill().transition(.opacity)
                }
            }
            .task(id: media.id) { await load() }
            // About 8 MB each: only those near the screen.
            .onDisappear { picture = nil }
    }

    private func load() async {
        var showing: String?
        if let remembered = HomeBannerPictures.url(for: media.id), await show(remembered) { showing = remembered }
        guard !Task.isCancelled else { return }
        let backdrop = await TMDBMetadata.backdrop(for: media).flatMap { TMDBImage.url(token: $0, pixelWidth: Self.width)?.absoluteString }
        guard let url = backdrop ?? (showing == nil ? media.bannerImage : nil), url != showing, await show(url) else { return }
        HomeBannerPictures.remember(url, for: media.id)
    }

    private func show(_ url: String) async -> Bool {
        guard let request = AnimeArtwork.request(id: media.id, kind: "banner", url: url, width: Self.width),
              let loaded = await ImageStore.shared.image(for: request, keepingInMemory: false), !Task.isCancelled else { return false }
        withAnimation(.easeOut(duration: 0.3)) { picture = loaded }
        return true
    }
}
