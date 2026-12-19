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
    @State private var isHovered = false

    private var height: CGFloat { width * 1.5 }

    var body: some View {
        Button { BocchiNavigation.shared.show(media) } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    AnimeCover(media: media)
                        .frame(width: width, height: height)
                        .clipped()
                        .cornerRadius(AppConstants.Layout.cardCornerRadius)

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
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { AnimeContextMenu(media: media) }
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
            Menu("Set Status") {
                ForEach(ALListStatus.allCases, id: \.self) { status in
                    Button(status.label) { ListActions.setStatus(status, for: media) }
                }
            }
            if media.mediaListEntry != nil {
                Button("Remove from List", role: .destructive) { ListActions.remove(media) }
            }
        }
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

extension EnvironmentValues {
    /// The language titles show in (Settings ▸ Interface), for cards.
    @Entry var titleLanguage: TitleLanguage = .romaji
    /// No AniList account: list actions are left out.
    @Entry var isBrowsingAsGuest = true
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
    }
}
