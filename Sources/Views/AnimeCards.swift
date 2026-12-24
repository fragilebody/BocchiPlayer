//
//  AnimeCards.swift
//  BocchiPlayer
//
//  Posters of AniList entries in rows and grids, in the style of KitaCore's `MediaPosterCard`, with what
//  an anime card needs: format and episodes, the next episode's airing, and the user's list status.
//

import AppKit
import SwiftUI
import KitaCore

/// Anime posters in a sideways row.
struct AnimePosterRow: View {
    let media: [ALMedia]
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.scoreFormat) private var scoreFormat

    var body: some View {
        let posters = DrawnPosters(titleLanguage: titleLanguage, isGuest: isGuest, scoreFormat: scoreFormat)
        CardRow(cards: media.map(posters.card), metrics: DrawnPosters.metrics,
                onSelect: { posters.open($0, in: media) }, menu: { posters.menu($0, in: media) }, onHover: DrawnPosters.preload)
    }
}

/// A grid of anime posters, inside a page that scrolls.
struct AnimeGrid: View {
    let media: [ALMedia]
    var onReachEnd: (() -> Void)? = nil
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.scoreFormat) private var scoreFormat

    var body: some View {
        let posters = DrawnPosters(titleLanguage: titleLanguage, isGuest: isGuest, scoreFormat: scoreFormat)
        CardGrid(ids: media.map { String($0.id) }, metrics: DrawnPosters.metrics, card: { posters.card(media[$0]) },
                 onSelect: { posters.open($0, in: media) }, menu: { posters.menu($0, in: media) }, onHover: DrawnPosters.preload,
                 onReachEnd: onReachEnd)
    }
}

/// `AnimePosterCard`s for a `CardRow` or `CardGrid`, which draw them once.
@MainActor
private struct DrawnPosters {
    let titleLanguage: TitleLanguage
    let isGuest: Bool
    let scoreFormat: ALScoreFormat

    static let metrics: CardRowMetrics = {
        let size = AppConstants.Layout.posterSize
        return CardRowMetrics(card: CGSize(width: size.width, height: size.height + 8 + AnimeCardCaption.height),
                              picture: CGRect(origin: .zero, size: size),
                              caption: CGRect(x: 0, y: size.height + 8, width: size.width, height: AnimeCardCaption.height),
                              sideInset: AppConstants.Layout.contentPadding)
    }()

    static func preload(_ id: String, isOver: Bool) {
        if let id = Int(id) { PagePreloader.shared.pointer(isOver: isOver, .media(id)) }
    }

    func open(_ id: String, in media: [ALMedia]) {
        if let media = media.first(where: { String($0.id) == id }) { BocchiNavigation.shared.show(media) }
    }

    func menu(_ id: String, in media: [ALMedia]) -> NSMenu? {
        media.first { String($0.id) == id }.map { NSHostingMenu(rootView: AnimeContextMenu(media: $0).environment(\.isBrowsingAsGuest, isGuest)) }
    }

    func card(_ media: ALMedia) -> RowCard {
        let size = AppConstants.Layout.posterSize, status = media.mediaListEntry?.status
        let score = AnimePosterCard.userScore(media, isGuest: isGuest), airing = AnimePosterCard.airingLabel(media.nextAiringEpisode, now: Date())
        let caption = AnimeCardCaption(title: media.title.display(titleLanguage), subtitle: AnimePosterCard.subtitle(media),
                                       score: score, format: scoreFormat, width: size.width)
        var tips: [CardTip] = []
        if let status { tips.append(CardTip(status.label, in: CGRect(x: size.width - 32, y: 0, width: 32, height: 32))) }
        if score != nil { tips.append(CardTip("Your rating", in: CGRect(x: size.width - 32, y: size.height + 8 + AnimeCardCaption.height - 14, width: 32, height: 14))) }
        return RowCard(id: String(media.id), picture: AnimeCover.request(media), symbol: "film", fill: Color(hex: media.coverImage?.color).map { NSColor($0) },
                       title: caption.title,
                       caption: CardPart("poster \(caption.title)\n\(caption.subtitle)\n\(score ?? 0) \(scoreFormat)") { caption },
                       badges: status == nil && airing == nil ? nil : CardPart("poster \(status?.rawValue ?? "") \(airing ?? "")") {
                           Color.clear
                               .overlay(alignment: .topTrailing) {
                                   if let badge = status.flatMap(ListStatusBadge.image) {
                                       Image(decorative: badge, scale: ListStatusBadge.scale).padding(6)
                                   }
                               }
                               .overlay(alignment: .bottomLeading) { if let airing { AiringBadge(label: airing) } }
                       },
                       tips: tips, label: caption.spokenLabel(status: status, airing: airing))
    }
}

/// When the next episode airs, on a poster.
private struct AiringBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.black.opacity(0.65), in: Capsule())
            .padding(6)
    }
}

/// A card's title (two lines kept for every title, so cards side by side are the same height), and
/// what it is with the user's rating below. Drawn in one piece: laid out as separate texts in stacks,
/// it cost more than the rest of the card, cover included.
struct AnimeCardCaption: View {
    let title: String
    let subtitle: String
    let score: Double?
    let format: ALScoreFormat
    let width: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    static let titleFont = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
    static let detailFont = NSFont.preferredFont(forTextStyle: .caption1)
    static let lineHeights: (title: CGFloat, detail: CGFloat) = {
        let layout = NSLayoutManager()
        return (layout.defaultLineHeight(for: titleFont).rounded(.up), layout.defaultLineHeight(for: detailFont).rounded(.up))
    }()
    private static let detailTop = 2 * lineHeights.title + 3.5
    static let height = detailTop + lineHeights.detail + 0.5

    var body: some View {
        Canvas { context, size in
            var detailWidth = size.width
            if let score {
                if format == .point3 {
                    let icon = CGRect(x: size.width - 11, y: Self.detailTop + (Self.lineHeights.detail - 11) / 2, width: 11, height: 11)
                    SmileyRatingIcon.draw(level: Int(score.rounded()), in: icon, of: context, with: .color(.userRating))
                    detailWidth = icon.minX - 4
                } else {
                    let star = Text(Image(systemName: "star.fill")).font(.system(size: 8))
                    let rating = context.resolve(Text("\(star)\u{200A}\(format.formatted(score))")
                        .font(.caption.monospacedDigit()).foregroundStyle(Color.userRating))
                    context.draw(rating, at: CGPoint(x: size.width, y: Self.detailTop), anchor: .topTrailing)
                    detailWidth = size.width - rating.measure(in: size).width - 4
                }
            }
            // AppKit's drawing, as a `Text` on screen uses: the canvas's own comes out lighter.
            Self.withAppKit(context, colorScheme) {
                // A little over the lines' height: a line that doesn't quite fit isn't drawn.
                Self.draw(title, Self.titleFont, .labelColor,
                          in: CGRect(x: 0, y: 0, width: size.width, height: 2 * Self.lineHeights.title + 3))
                Self.draw(subtitle, Self.detailFont, .secondaryLabelColor,
                          in: CGRect(x: 0, y: Self.detailTop, width: detailWidth, height: Self.lineHeights.detail + 3))
            }
        }
        .frame(width: width, height: Self.height)
    }

    /// Runs `draw` with AppKit drawing into `context`, in the window's colors.
    static func withAppKit(_ context: GraphicsContext, _ colorScheme: ColorScheme, _ draw: () -> Void) {
        context.withCGContext { cg in
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance(draw)
        }
    }

    /// Breaks lines as `Text` does: no word left alone on the second.
    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakStrategy = .standard
        return style
    }()

    static func draw(_ text: String, _ font: NSFont, _ color: NSColor, in rect: CGRect) {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
            .draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Whether `text` needs more than one line of `width`.
    static func wraps(_ text: String, _ font: NSFont, width: CGFloat) -> Bool {
        NSAttributedString(string: text, attributes: [.font: font]).size().width > width
    }

    /// The card as VoiceOver reads it.
    func spokenLabel(status: ALListStatus?, airing: String?) -> String {
        let rating = score.map { score in
            format == .point3 ? SmileyRatingIcon.label(level: Int(score.rounded())) : "Your rating \(format.formatted(score))"
        }
        return [title, subtitle, status?.label, rating, airing].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The mark on a poster of the list it is in, one picture for every card: a symbol drawn into each
/// card's own layer took a good part of the time it takes to show a card.
enum ListStatusBadge {
    static let scale: CGFloat = 2
    private static var images: [ALListStatus: CGImage] = [:]

    static func image(_ status: ALListStatus) -> CGImage? {
        if let made = images[status] { return made }
        let renderer = ImageRenderer(content: Image(systemName: status.systemImage)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(5)
            .background(.black.opacity(0.55), in: Circle()))
        renderer.scale = scale
        let image = renderer.cgImage
        images[status] = image
        return image
    }
}

/// An anime's cover image, its color behind it while it loads.
struct AnimeCover: View {
    let media: ALMedia

    var body: some View {
        let placeholder = Rectangle().fill(Color(hex: media.coverImage?.color) ?? Color.secondary.opacity(0.15))
        CachedImage(Self.request(media)) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(2 / 3, contentMode: .fill)
            } else {
                placeholder.overlay(Image(systemName: "film").font(.title2).foregroundStyle(.secondary))
            }
        }
    }

    static func request(_ media: ALMedia) -> ArtworkRequest? {
        AnimeArtwork.request(id: media.id, kind: "cover", url: media.coverImage?.best)
    }
}

/// Right-click on an anime: list status and favourite, as on its page.
struct AnimeContextMenu: View {
    let media: ALMedia
    @Environment(\.isBrowsingAsGuest) private var isGuest

    var body: some View {
        Button("Open") { BocchiNavigation.shared.show(media) }
        if !isGuest {
            Divider()
            Menu("Set Status") { ListStatusPicker(media: media) }
            if media.mediaListEntry != nil {
                Button("Remove from List…", role: .destructive) { ListActions.confirmRemoval(media) }
            }
        }
    }
}

/// The AniList lists as menu items, with a checkmark on the one the anime is in.
struct ListStatusPicker: View {
    let media: ALMedia

    var body: some View {
        Picker("Status", selection: Binding(get: { media.mediaListEntry?.status },
                                            set: { status in if let status { ListActions.setStatus(status, for: media) } })) {
            ForEach(ALListStatus.allCases, id: \.self) { Text($0.label).tag(ALListStatus?.some($0)) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}
