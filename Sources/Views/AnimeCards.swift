//
//  AnimeCards.swift
//  BocchiPlayer
//
//  A poster card for an AniList entry, in the style of KitaCore's `MediaPosterCard`, with what an
//  anime card needs: format and episodes, the next episode's airing, and the user's list status.
//

import AppKit
import SwiftUI
import KitaCore

/// Grids and rows build these while they scroll, dozens a second, so it is made of few views: the
/// caption is one drawing, the badge a ready-made picture, and tooltips are there only under the pointer.
struct AnimePosterCard: View {
    let media: ALMedia
    var width: CGFloat = AppConstants.Layout.posterSize.width
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.scoreFormat) private var scoreFormat
    @State private var isHovered = false

    private var height: CGFloat { width * 1.5 }

    var body: some View {
        let title = media.title.display(titleLanguage)
        let caption = AnimeCardCaption(title: title, subtitle: Self.subtitle(media), score: userScore, format: scoreFormat, width: width)
        Button { BocchiNavigation.shared.show(media) } label: {
            VStack(alignment: .leading, spacing: 8) {
                AnimeCover(media: media)
                    .frame(width: width, height: height)
                    .clipShape(.rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if let status = media.mediaListEntry?.status, let badge = ListStatusBadge.image(status) {
                            Image(decorative: badge, scale: ListStatusBadge.scale)
                                .padding(6)
                                .overlay { if isHovered { Color.clear.contentShape(Rectangle()).help(status.label) } }
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let airing = nextAiringLabel {
                            AiringBadge(label: airing)
                        }
                    }
                    .hoverPop(isHovered)
                caption
                    .overlay(alignment: .bottomTrailing) {
                        if isHovered, userScore != nil {
                            Color.clear.frame(width: 32, height: 14).contentShape(Rectangle()).help("Your rating")
                        }
                    }
            }
        }
        .buttonStyle(.plain)
        .onHover { isOver in
            isHovered = isOver
            PagePreloader.shared.pointer(isOver: isOver, .media(media.id))
        }
        .contextMenu { AnimeContextMenu(media: media) }
        .accessibilityLabel(caption.spokenLabel(status: media.mediaListEntry?.status, airing: nextAiringLabel))
    }

    private var userScore: Double? { Self.userScore(media, isGuest: isGuest) }

    static func userScore(_ media: ALMedia, isGuest: Bool) -> Double? {
        guard !isGuest, let score = media.mediaListEntry?.score, score > 0 else { return nil }
        return score
    }

    static func subtitle(_ media: ALMedia) -> String {
        var parts: [String] = []
        if let format = AniListMapper.formatLabel(media.format) { parts.append(format) }
        if let entry = media.mediaListEntry, let progress = entry.progress, progress > 0, !media.isMovie {
            parts.append("\(progress)/\(media.episodes.map(String.init) ?? "?")")
        } else if let episodes = media.episodes, !media.isMovie {
            parts.append("\(episodes) ep")
        } else if let year = media.seasonYear {
            parts.append(String(year))
        }
        if let score = media.averageScore { parts.append("★ \(String(format: "%.1f", Double(score) / 10))") }
        return parts.joined(separator: " · ")
    }

    private var nextAiringLabel: String? {
        Self.airingLabel(media.nextAiringEpisode, now: Date())
    }

    /// From when it airs: the time left in AniList's answer is from when that was fetched, hours ago maybe.
    static func airingLabel(_ next: ALNextAiring?, now: Date) -> String? {
        guard let next, let airingAt = next.airingAt else { return nil }
        let seconds = airingAt - Int(now.timeIntervalSince1970)
        return seconds > 0 ? "Ep \(next.episode) in \(shortDuration(seconds))" : nil
    }

    static func shortDuration(_ seconds: Int) -> String {
        if seconds >= 86_400 { return "\(seconds / 86_400)d" }
        if seconds >= 3600 { return "\(seconds / 3600)h" }
        return "\(max(1, seconds / 60))m"
    }
}

/// Anime posters in a sideways row: `AnimePosterCard`s drawn into a `CardRow`.
struct AnimePosterRow: View {
    let media: [ALMedia]
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.scoreFormat) private var scoreFormat

    private static let metrics: CardRowMetrics = {
        let size = AppConstants.Layout.posterSize
        return CardRowMetrics(card: CGSize(width: size.width, height: size.height + 8 + AnimeCardCaption.height),
                              picture: CGRect(origin: .zero, size: size),
                              caption: CGRect(x: 0, y: size.height + 8, width: size.width, height: AnimeCardCaption.height),
                              sideInset: AppConstants.Layout.contentPadding)
    }()

    var body: some View {
        CardRow(cards: media.map(card), metrics: Self.metrics,
                onSelect: { id in if let media = media(id) { BocchiNavigation.shared.show(media) } },
                menu: { id in media(id).map { NSHostingMenu(rootView: AnimeContextMenu(media: $0).environment(\.isBrowsingAsGuest, isGuest)) } },
                onHover: { id, isOver in if let id = Int(id) { PagePreloader.shared.pointer(isOver: isOver, .media(id)) } })
    }

    private func media(_ id: String) -> ALMedia? { media.first { String($0.id) == id } }

    private func card(_ media: ALMedia) -> RowCard {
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

/// Artwork straight from AniList's image URLs, kept in KitaCore's `ImageStore` like the server's.
/// AniList serves fixed sizes only; covers use `extraLarge` (about 460 px wide, the smallest that is
/// sharp on a Retina card) and `ImageStore` scales it down to `width` as it decodes.
///
/// `width` is the card's own pixel width, not rounded up to one of `AppConstants.Images.widthBuckets`
/// as the server's images are: AniList's file is the same whatever the width, so rounding up would
/// only decode every cover larger (400 px for a 280 px card, nearly twice the memory) than it shows.
enum AnimeArtwork {
    @MainActor
    static func request(id: Int, kind: String, url: String?, width: Int = Int(AppConstants.Images.posterWidth) * 2) -> ArtworkRequest? {
        guard let url, let parsed = URL(string: url) else { return nil }
        // AniList's images are public: kept once for every account.
        return ArtworkRequest(account: "anilist", ownerId: String(id), kind: kind, tag: url,
                              width: width, url: parsed)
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

/// List changes from cards and pages, with errors shown the app's usual way.
@MainActor
enum ListActions {
    static func setStatus(_ status: ALListStatus, for media: ALMedia) {
        guard status != media.mediaListEntry?.status else { return }
        edit(media, undo: "Status Change", failure: "Couldn't update your list") { ListProgress.afterPicking(status, for: $0) }
    }

    static func setScore(_ score: Double, format: ALScoreFormat, for media: ALMedia) {
        let normalized = format.normalized(score)
        if normalized <= 0, media.mediaListEntry == nil { return }
        edit(media, undo: "Rating Change", failure: "Couldn't update your rating") { _ in
            AniListClient.EntryChange(score: normalized)
        }
    }

    private static func edit(_ media: ALMedia, undo name: String, failure: String,
                             _ change: @escaping @Sendable (ALMedia) -> AniListClient.EntryChange?) {
        Task {
            do {
                try await ListEdits.shared.perform(name, mediaId: media.id, change)
            } catch {
                AppState.shared.errorMessage = "\(failure): \(error.localizedDescription)"
            }
        }
    }

    /// Asks first: AniList deletes the rating and notes with the entry, and Undo can't bring notes back.
    static func confirmRemoval(_ media: ALMedia) {
        let alert = NSAlert()
        alert.messageText = "Remove \(media.title.display(BocchiSettings.shared.titleLanguage)) from your list?"
        alert.informativeText = "AniList deletes its status, progress, rating and notes. This can't be undone."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { remove(media) }
    }

    private static func remove(_ media: ALMedia) {
        Task {
            do {
                try await AnimeCatalog.shared.edit(media.id, by: .user) { _ in .remove }
            } catch {
                AppState.shared.errorMessage = "Couldn't update your list: \(error.localizedDescription)"
            }
        }
    }
}

extension Color {
    /// The user's own rating: yellow, darker in light mode where yellow text can't be read.
    static let userRating = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .systemYellow
            : NSColor(red: 0.6, green: 0.42, blue: 0, alpha: 1)
    })

    /// "#e4a15d"
    init?(hex: String?) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
                  blue: Double(value & 0xff) / 255)
    }
}

/// A grid of poster cards.
struct AnimeGrid: View {
    let media: [ALMedia]
    var onReachEnd: (() -> Void)? = nil

    var body: some View {
        LazyVGrid(columns: MediaGrid.columns, alignment: .leading, spacing: 24) {
            ForEach(Array(media.enumerated()), id: \.element.id) { index, item in
                AnimePosterCard(media: item)
                    .onAppear {
                        if index >= media.count - AppConstants.API.prefetchThreshold { onReachEnd?() }
                    }
            }
        }
    }
}

/// The user's personal AniList rating in yellow, formatted for their AniList scoring system.
struct UserRatingBadge: View {
    let score: Double
    let format: ALScoreFormat
    var compact: Bool = false

    var body: some View {
        Group {
            if format == .point3 {
                SmileyRatingIcon(level: Int(score.rounded()), size: compact ? 11 : 15)
            } else {
                HStack(spacing: compact ? 2 : 4) {
                    Image(systemName: "star.fill")
                        .imageScale(compact ? .small : .medium)
                    Text(format.formatted(score))
                        .monospacedDigit()
                }
            }
        }
        .foregroundStyle(Color.userRating)
    }
}

/// Crisp vector smiley for AniList's 3-point scoring format (`1` = frown, `2` = neutral, `3` = smile).
struct SmileyRatingIcon: View {
    let level: Int
    var size: CGFloat = 15

    var body: some View {
        Canvas { context, canvasSize in
            Self.draw(level: level, in: CGRect(origin: .zero, size: canvasSize), of: context, with: .foreground)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(Self.label(level: level))
    }

    static func label(level: Int) -> String { level <= 1 ? "Disliked" : level == 2 ? "Neutral" : "Liked" }

    static func draw(level: Int, in rect: CGRect, of context: GraphicsContext, with style: GraphicsContext.Shading) {
        var context = context
        context.translateBy(x: rect.minX, y: rect.minY)
        let s = min(rect.width, rect.height)
        let lineWidth = max(1.2, s * 0.11)
        let inset = lineWidth / 2 + 0.5
        let circleRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        context.stroke(Path(ellipseIn: circleRect), with: style, lineWidth: lineWidth)

        let eyeRadius = max(0.9, s * 0.075)
        let eyeY = s * 0.39
        for eyeX in [s * 0.35, s * 0.65] {
            let eye = CGRect(x: eyeX - eyeRadius, y: eyeY - eyeRadius, width: eyeRadius * 2, height: eyeRadius * 2)
            context.fill(Path(ellipseIn: eye), with: style)
        }

        var mouth = Path()
        let leftX = s * 0.31
        let rightX = s * 0.69
        switch level {
        case ...1:
            mouth.move(to: CGPoint(x: leftX, y: s * 0.72))
            mouth.addQuadCurve(to: CGPoint(x: rightX, y: s * 0.72), control: CGPoint(x: s * 0.5, y: s * 0.54))
        case 2:
            mouth.move(to: CGPoint(x: leftX, y: s * 0.65))
            mouth.addLine(to: CGPoint(x: rightX, y: s * 0.65))
        default:
            mouth.move(to: CGPoint(x: leftX, y: s * 0.60))
            mouth.addQuadCurve(to: CGPoint(x: rightX, y: s * 0.60), control: CGPoint(x: s * 0.5, y: s * 0.78))
        }
        context.stroke(mouth, with: style, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }
}

extension EnvironmentValues {
    /// The language titles show in (Settings ▸ Interface), for cards.
    @Entry var titleLanguage: TitleLanguage = .romaji
    /// No AniList account: list actions are left out.
    @Entry var isBrowsingAsGuest = true
    /// The signed-in user's AniList scoring format, for poster cards and rating controls.
    @Entry var scoreFormat: ALScoreFormat = .point10
}

/// Puts what every card reads into the environment, once for the window. A card observing
/// `BocchiSettings` or `SettingsStore` itself was one subscription per card, and any setting that
/// changed redrew every card; through the environment only a change of these values reaches them.
struct CardEnvironment: ViewModifier {
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var appState = AppState.shared

    func body(content: Content) -> some View {
        content
            .environment(\.titleLanguage, settings.titleLanguage)
            .environment(\.isBrowsingAsGuest, appState.isBrowsingAsGuest)
            .environment(\.scoreFormat, settings.scoreFormat)
    }
}
