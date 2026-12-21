//
//  AnimeCards.swift
//  BocchiPlayer
//
//  A poster card for an AniList entry, in the style of KitaCore's `MediaPosterCard`, with what an
//  anime card needs: format and episodes, the next episode's airing, and the user's list status.
//

import SwiftUI
import KitaCore

struct AnimePosterCard: View {
    let media: ALMedia
    var width: CGFloat = AppConstants.Layout.posterSize.width
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.scoreFormat) private var scoreFormat
    @State private var isHovered = false

    private var height: CGFloat { width * 1.5 }

    var body: some View {
        Button { BocchiNavigation.shared.show(media) } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    AnimeCover(media: media)
                        .frame(width: width, height: height)
                        .clipShape(.rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))

                    if let status = media.mediaListEntry?.status {
                        Image(systemName: status.systemImage)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(6)
                            .help(status.label)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let airing = nextAiringLabel {
                        Text(airing)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(6)
                    }
                }
                .hoverPop(isHovered)

                VStack(alignment: .leading, spacing: 2) {
                    Text(media.title.display(titleLanguage))
                        .font(.subheadline)
                        .fontWeight(.medium)
                        // Two lines kept for every title, so cards side by side are the same height.
                        .lineLimit(2, reservesSpace: true)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let score = userScore {
                            Spacer(minLength: 2)
                            UserRatingBadge(score: score, format: scoreFormat, compact: true)
                                .fixedSize()
                                .help("Your rating")
                        }
                    }
                    .font(.caption)
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { AnimeContextMenu(media: media) }
    }

    private var userScore: Double? {
        guard !isGuest, let score = media.mediaListEntry?.score, score > 0 else { return nil }
        return score
    }

    private var subtitle: String {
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
        guard let next = media.nextAiringEpisode, let seconds = next.timeUntilAiring else { return nil }
        return "Ep \(next.episode) in \(Self.shortDuration(seconds))"
    }

    static func shortDuration(_ seconds: Int) -> String {
        if seconds >= 86_400 { return "\(seconds / 86_400)d" }
        if seconds >= 3600 { return "\(seconds / 3600)h" }
        return "\(max(1, seconds / 60))m"
    }
}

/// An anime's cover image, its color behind it while it loads.
struct AnimeCover: View {
    let media: ALMedia

    var body: some View {
        let placeholder = Rectangle().fill(Color(hex: media.coverImage?.color) ?? Color.secondary.opacity(0.15))
        CachedImage(request) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(2 / 3, contentMode: .fill)
            } else {
                placeholder.overlay(Image(systemName: "film").font(.title2).foregroundStyle(.secondary))
            }
        }
    }

    private var request: ArtworkRequest? {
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
                Button("Remove from List", role: .destructive) { ListActions.remove(media) }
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
        Task {
            do {
                var change = AniListClient.EntryChange(status: status)
                if status == .completed {
                    change.progress = media.episodes
                    change.completedAt = .from(Date())
                }
                if status == .current, media.mediaListEntry?.startedAt?.year == nil { change.startedAt = .from(Date()) }
                try await AnimeCatalog.shared.save(change, mediaId: media.id)
            } catch {
                AppState.shared.errorMessage = "Couldn't update your list: \(error.localizedDescription)"
            }
        }
    }

    static func setScore(_ score: Double, format: ALScoreFormat, for media: ALMedia) {
        let normalized = format.normalized(score)
        if normalized <= 0, media.mediaListEntry == nil { return }
        Task {
            do {
                try await AnimeCatalog.shared.save(AniListClient.EntryChange(score: normalized), mediaId: media.id)
            } catch {
                AppState.shared.errorMessage = "Couldn't update your rating: \(error.localizedDescription)"
            }
        }
    }

    static func remove(_ media: ALMedia) {
        Task {
            do {
                try await AnimeCatalog.shared.removeFromList(mediaId: media.id)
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
            let s = min(canvasSize.width, canvasSize.height)
            let lineWidth = max(1.2, s * 0.11)
            let inset = lineWidth / 2 + 0.5
            let circleRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
            let style = GraphicsContext.Shading.foreground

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
        .frame(width: size, height: size)
        .accessibilityLabel(level <= 1 ? "Disliked" : level == 2 ? "Neutral" : "Liked")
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
