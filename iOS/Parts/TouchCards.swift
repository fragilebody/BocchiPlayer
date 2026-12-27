//
//  TouchCards.swift
//  BocchiPlayer (iOS)
//
//  The cards of the pages' rows and grids: posters, and episodes to go on with.
//

import SwiftUI
import KitaCore

enum TouchLayout {
    /// From the screen's edge to what a page shows.
    static let margin: CGFloat = 20
    static let radius: CGFloat = 12
    static let cardSpacing: CGFloat = 12

    /// A poster in a row.
    static func posterWidth(_ size: UserInterfaceSizeClass?, _ type: DynamicTypeSize) -> CGFloat { (size == .regular ? 150 : 124) * scale(type) }
    /// The narrowest in a grid.
    static func columnWidth(_ size: UserInterfaceSizeClass?, _ type: DynamicTypeSize) -> CGFloat { (size == .regular ? 140 : 104) * scale(type) }
    /// An episode in a row.
    static func episodeWidth(_ size: UserInterfaceSizeClass?, _ type: DynamicTypeSize) -> CGFloat { (size == .regular ? 300 : 248) * scale(type) }
    /// Cards are wider with the largest letters, or only a few would fit below them.
    static func scale(_ type: DynamicTypeSize) -> CGFloat { type.isAccessibilitySize ? 1.35 : 1 }

    /// Pixels of a card's cover. An anime's page asks for the same one, which is then there at once.
    static let coverWidth = 480
    /// Whether artwork filling `size` is better one of `TallPictures`.
    nonisolated static func isTall(_ size: CGSize) -> Bool { size.width < size.height }
}

/// Artwork to the screen's edges on a phone on its side, beside the camera too. Not under an iPad's sidebar, which would
/// hide part of it.
struct ReachesSides: ViewModifier {
    @Environment(\.verticalSizeClass) private var height

    func body(content: Content) -> some View {
        content.ignoresSafeArea(edges: height == .compact ? .horizontal : [])
    }
}

/// Things side by side, or one below the other when the letters are too large for that.
struct AdaptiveLine<Content: View>: View {
    var alignment = VerticalAlignment.center
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

/// Text below a picture in a row, as tall as the longest may get. A lazy row is as tall as its first card, and one with
/// more text than that would take the difference from its picture.
struct ReservedLines: ViewModifier {
    let lines: [(font: Font, count: Int)]
    var alignment = Alignment.topLeading

    func body(content: Content) -> some View {
        ZStack(alignment: alignment) {
            VStack(spacing: 2) {
                ForEach(lines.indices, id: \.self) { Text(" ").font(lines[$0].font).lineLimit(lines[$0].count, reservesSpace: true) }
            }
            .hidden()
            content
        }
    }
}

/// A titled row of cards that scrolls sideways. With `onShowAll` its title is a button.
struct TouchShelf<Cards: View>: View {
    let title: String
    var onShowAll: (() -> Void)?
    @ViewBuilder let cards: Cards

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfTitle(title: title, onShowAll: onShowAll)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TouchLayout.cardSpacing) { cards }
                    .scrollTargetLayout()
            }
            .contentMargins(.horizontal, TouchLayout.margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }
}

struct ShelfTitle: View {
    let title: String
    var onShowAll: (() -> Void)?

    var body: some View {
        Group {
            if let onShowAll {
                Button(action: onShowAll) {
                    HStack(spacing: 5) {
                        Text(title)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                Text(title)
            }
        }
        .font(.title3.bold())
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, TouchLayout.margin)
    }
}

/// An anime: its cover, the list it is in, and when it airs next. Without a `width` it fills its column.
struct TouchPoster: View {
    let media: ALMedia
    var width: CGFloat?
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.scoreFormat) private var scoreFormat
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let status = media.mediaListEntry?.status
        let airing = AnimePosterCard.airingLabel(media.nextAiringEpisode, now: Date())
        let score = AnimePosterCard.userScore(media, isGuest: isGuest)
        Button { BocchiNavigation.shared.show(media) } label: {
            VStack(alignment: .leading, spacing: 7) {
                CoverPicture(media: media)
                    .overlay(alignment: .topTrailing) {
                        if let status {
                            Image(systemName: status.systemImage)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(.black.opacity(0.55), in: .circle)
                                .padding(6)
                                .accessibilityLabel(status.label)
                        }
                    }
                    .overlay(alignment: .bottomLeading) { if let airing { PictureLabel(text: airing).padding(6) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(media.title.display(titleLanguage))
                        .font(.footnote.weight(.medium))
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    HStack(spacing: 4) {
                        // The user's own score takes the place of the average: there is no room for both.
                        Text(AnimePosterCard.subtitle(media, withAverage: score == nil)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if let score {
                            UserRatingBadge(score: score, format: scoreFormat, compact: true)
                        }
                    }
                    .font(.caption2)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
                .multilineTextAlignment(.leading)
                // A grid makes its rows as tall as they have to be.
                .modifier(ReservedLines(lines: width == nil ? [] : typeSize.isAccessibilitySize ? [(.footnote, 3), (.caption2, 2)]
                    : [(.footnote, 2), (.caption2, 1)]))
            }
            .frame(width: width)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .contextMenu { AnimeListMenu(media: media) }
    }
}

struct CoverPicture: View {
    let media: ALMedia

    var body: some View {
        // The picture in an overlay: it takes the shape it is given, not its own.
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay { AnimeCover(media: media, width: TouchLayout.coverWidth) }
            .clipShape(.rect(cornerRadius: TouchLayout.radius))
    }
}

/// White on dark, over a picture.
struct PictureLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.65), in: .capsule)
    }
}

/// What can be done with an anime from its card or page: the list it is in.
struct AnimeListMenu: View {
    let media: ALMedia
    @Environment(\.isBrowsingAsGuest) private var isGuest

    var body: some View {
        if !isGuest {
            ListStatusPicker(media: media)
            if media.mediaListEntry != nil {
                Button("Remove from List…", systemImage: "trash", role: .destructive) { TouchNavigation.shared.removing = media }
            }
        }
    }
}

/// An episode's picture, how far it was watched, and whether it was.
struct EpisodePicture: View {
    @Shown var item: MediaItem
    /// Not on a card for going on with an episode, which may have been watched before.
    var showsPlayed = true

    private var progress: Double { item.resumePercentage }
    private var isPlayed: Bool { showsPlayed && item.isPlayed }

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                CachedImage(Artwork.request(item, .thumb, width: AppConstants.Images.thumbWidth)) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Rectangle().fill(.quaternary)
                            .overlay(Image(systemName: "play.rectangle").font(.title2).foregroundStyle(.tertiary))
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if isPlayed {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, .green)
                        .padding(7)
                        .accessibilityLabel("Watched")
                }
            }
            .overlay(alignment: .bottom) {
                if progress > 0, !isPlayed { WatchedBar(progress: progress).padding(8) }
            }
            .clipShape(.rect(cornerRadius: TouchLayout.radius))
    }
}

struct WatchedBar: View {
    let progress: Double

    var body: some View {
        Capsule().fill(.black.opacity(0.45))
            .overlay(alignment: .leading) {
                GeometryReader { bar in
                    Capsule().fill(.tint).frame(width: max(4, bar.size.width * min(progress, 1)))
                }
            }
            .frame(height: 4)
            .accessibilityLabel("\(Int(progress * 100)) percent watched")
    }
}

/// An episode to go on with. Its play button plays it, the rest of the card opens its anime.
struct ResumeCard: View {
    @Shown var item: MediaItem
    let width: CGFloat
    /// Takes it out of the row; nil offers no such thing.
    var onRemove: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button { AppState.shared.showDetail(for: item) } label: {
            VStack(alignment: .leading, spacing: 7) {
                EpisodePicture(item: item, showsPlayed: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.seriesName ?? item.displayTitle).font(.footnote.weight(.medium))
                    Text([item.seriesName == nil ? nil : item.displayTitle, item.timeLeft].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .multilineTextAlignment(.leading)
                .modifier(ReservedLines(lines: typeSize.isAccessibilitySize ? [(.footnote, 2), (.caption, 2)] : [(.footnote, 1), (.caption, 1)]))
            }
            .frame(width: width)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the anime")
        .overlay(alignment: .top) {
            // In the middle of the picture, over the card's own button.
            Button(action: play) {
                Image(systemName: "play.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.45), in: .circle)
                    // A near miss is meant for it too.
                    .padding(10)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(item.displayTitle)")
            .frame(height: width * 9 / 16)
        }
        .contextMenu {
            Button("Play", systemImage: "play", action: play)
            Button("Show Anime", systemImage: "info.circle") { AppState.shared.showDetail(for: item) }
            if let onRemove { Button("Remove from Continue Watching", systemImage: "eye.slash", role: .destructive, action: onRemove) }
        }
    }

    private func play() { PlaybackManager.shared.startPlayback(item: item) }
}

/// Posters in as many columns as fit.
struct TouchPosterGrid: View {
    let media: [ALMedia]
    var onReachEnd: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: TouchLayout.columnWidth(sizeClass, typeSize)), spacing: TouchLayout.cardSpacing, alignment: .top)],
                  spacing: 20) {
            ForEach(media) { media in
                TouchPoster(media: media)
                    .onAppear { if media.id == self.media.last?.id { onReachEnd?() } }
            }
        }
        .padding(.horizontal, TouchLayout.margin)
    }
}
