//
//  LibraryParts.swift
//  BocchiPlayer
//
//  What the Library's pages show of an episode on disk, and how they get it.
//

import SwiftUI
import KitaCore

/// What a line shows of its episode. Values rather than the item: two copies of a `MediaItem` are equal when
/// their ids are, so a line stayed as it was when the title or picture came in later.
struct LibraryEpisode: Equatable {
    var title: String
    var overview: String?
    var picture: ArtworkRequest?
    var timeLeft: String?
    /// How far it was watched, 0 to 1, while it was left in the middle.
    var progress: Double?
    var isPlayed = false

    init(_ file: LibraryFile, in details: LibraryDetails, of media: ALMedia) {
        let item = file.episode.flatMap { details.episodes[$0] }
        title = file.title(item, media: media)
        overview = item?.overview
        picture = item.flatMap { Artwork.request($0, .thumb, width: AppConstants.Images.episodeThumbWidth) }
        timeLeft = item?.timeLeft
        progress = timeLeft == nil ? nil : item.map { $0.resumePositionSeconds / $0.durationSeconds }
        isPlayed = item?.isPlayed == true
    }
}

extension View {
    /// An anime's artwork and the titles, pictures and progress of its episodes, again after something was watched.
    func loadsDetails(of anime: LibraryAnime, into details: Binding<LibraryDetails>) -> some View {
        modifier(LibraryDetailsLoader(anime: anime, details: details))
    }
}

private struct LibraryDetailsLoader: ViewModifier {
    let anime: LibraryAnime
    @Binding var details: LibraryDetails
    @ObservedObject private var appState = AppState.shared

    private struct Key: Equatable {
        var id: Int
        var unwatched: Int
        var isKnown: Bool
        var watchState: Int
    }

    func body(content: Content) -> some View {
        content
            .task(id: Key(id: anime.id, unwatched: anime.unwatched, isKnown: anime.media != nil, watchState: appState.watchStateRevision)) {
                await load()
            }
            .onReceive(NotificationCenter.default.publisher(for: .animeDataChanged)) { note in
                if note.object as? Int == anime.id { Task { await load() } }
            }
    }

    private func load() async {
        guard let media = anime.media else { return }
        let loaded = await LibraryActions.details(of: media)
        if !Task.isCancelled { details = loaded }
    }
}
