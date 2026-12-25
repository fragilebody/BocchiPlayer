//
//  AnimeParts.swift
//  BocchiPlayer
//
//  Small views that the Mac's pages and the iPhone's both show.
//

import SwiftUI
import KitaCore

/// An anime's cover image, its color behind it while it loads.
struct AnimeCover: View {
    let media: ALMedia
    /// In pixels.
    var width = Int(AppConstants.Images.posterWidth) * 2

    var body: some View {
        let placeholder = Rectangle().fill(Color(hex: media.coverImage?.color) ?? Color.secondary.opacity(0.15))
        CachedImage(Self.request(media, width: width)) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(2 / 3, contentMode: .fill)
            } else {
                placeholder.overlay(Image(systemName: "film").font(.title2).foregroundStyle(.secondary))
            }
        }
    }

    static func request(_ media: ALMedia, width: Int = Int(AppConstants.Images.posterWidth) * 2) -> ArtworkRequest? {
        AnimeArtwork.request(id: media.id, kind: "cover", url: media.coverImage?.best, width: width)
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
