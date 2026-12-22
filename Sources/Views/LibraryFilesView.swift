//
//  LibraryFilesView.swift
//  BocchiPlayer
//
//  One anime's files, opened from its poster in the Library: laid out like an album, with the cover and
//  what to play next above the episodes on disk, from the first. Plain on purpose: the artwork header
//  belongs to the anime's own page (`AnimeDetailView`), and the two shouldn't be mixed up.
//

import SwiftUI
import KitaCore

struct LibraryFilesView: View {
    let mediaId: Int
    @ObservedObject private var appState = AppState.shared
    @Environment(\.isPageCovered) private var isCovered
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var details = LibraryDetails()
    private let library = LibraryModel.shared

    var body: some View {
        let anime = library.anime.first { $0.id == mediaId }
        QuietScrollView {
            if let anime {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LibraryFilesHeader(anime: anime, details: details)
                        .padding(.bottom, 28)
                    ForEach(anime.files) { file in
                        Divider()
                        LibraryFileRow(file: file, episode: LibraryEpisode(file, in: details, of: anime.shownMedia), media: anime.shownMedia)
                    }
                    Divider()
                }
                .padding(.horizontal, AppConstants.Layout.detailPadding)
                .padding(.top, 8)
                .padding(.bottom, AppConstants.Layout.detailPadding)
                .loadsDetails(of: anime, into: $details)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .navigationTitle(anime?.title(titleLanguage) ?? "Library")
        // The header has it.
        .toolbar(removing: .title)
        // As on the anime's page: coming back from there, the bar would flash over its artwork.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // Everything it lists is in memory.
        .onAppear { appState.pageSlide.ready() }
        // Its last file is gone, or belongs to another anime now.
        .onChange(of: anime == nil) { _, isGone in if isGone, !isCovered { appState.closeDetail() } }
    }
}

private struct LibraryFilesHeader: View {
    let anime: LibraryAnime
    let details: LibraryDetails
    @Environment(\.titleLanguage) private var titleLanguage

    var body: some View {
        HStack(alignment: .bottom, spacing: 28) {
            AnimeCover(media: anime.shownMedia)
                .frame(width: 176, height: 264)
                .clipShape(.rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                .opacity(anime.isConnected ? 1 : 0.45)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(anime.title(titleLanguage)).font(.largeTitle.bold()).lineLimit(2)
                Text(anime.facts).foregroundStyle(.secondary).lineLimit(1)
                Text(anime.longSummary).foregroundStyle(.secondary).lineLimit(1)
                if let overview = details.overview ?? anime.shownMedia.plainDescription {
                    Text(overview)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .lineLimit(3)
                        .help(overview)
                        .padding(.top, 10)
                }
                LibraryFilesActions(anime: anime, episodes: details.episodes)
                    .padding(.top, 16)
            }
            .frame(maxWidth: AppConstants.Layout.detailTextMaxWidth, alignment: .leading)
        }
    }
}

private struct LibraryFilesActions: View {
    let anime: LibraryAnime
    let episodes: [Int: MediaItem]
    @Environment(\.isPageCovered) private var isCovered

    var body: some View {
        HStack(spacing: 10) {
            if let next = anime.nextFile(episodes) {
                Button { LibraryActions.play(next, media: anime.shownMedia) } label: {
                    Label(anime.playTitle(next, episodes), systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                // Under the anime's page, Return is that page's.
                .keyboardShortcut(isCovered ? nil : .defaultAction)
            }
            Button("Show Anime") { BocchiNavigation.shared.show(mediaId: anime.id) }
            Menu {
                LibraryAnimeMenu(anime: anime, isOnPage: true)
            } label: {
                Image(systemName: "ellipsis").frame(height: 17).accessibilityLabel("More")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
        .controlSize(.large)
    }
}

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

/// An episode's picture and what it is about, with the file it is.
private struct LibraryFileRow: View {
    let file: LibraryFile
    let episode: LibraryEpisode
    let media: ALMedia
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            LibraryStill(file: file, episode: episode, size: CGSize(width: 160, height: 90), isHovered: isHovered, play: play)
                .accessibilityLabel("Play \(episode.title)")
            VStack(alignment: .leading, spacing: 4) {
                Text(episode.title).font(.headline).lineLimit(1)
                if let overview = episode.overview {
                    Text(overview).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            Spacer(minLength: 24)
            LibraryFileFacts(file: file, episode: episode)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .opacity(file.isConnected ? 1 : 0.45)
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: play)
        .help(file.name)
        .contextMenu { LibraryFileMenu(file: file, media: media) }
    }

    private func play() { if file.isConnected { LibraryActions.play(file, media: media) } }
}

/// An episode's picture, which plays it, with how far it was watched.
struct LibraryStill: View {
    let file: LibraryFile
    let episode: LibraryEpisode
    let size: CGSize
    let isHovered: Bool
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            CachedImage(episode.picture) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay { if !isHovered { Image(systemName: "play.rectangle").imageScale(.large).foregroundStyle(.tertiary) } }
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay {
                if isHovered, file.isConnected {
                    Color.black.opacity(0.35)
                    Image(systemName: "play.fill").font(.system(size: size.height * 0.26)).foregroundStyle(.white)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let progress = episode.progress {
                    Color.accentColor.frame(width: size.width * progress, height: 3)
                }
            }
            .clipShape(.rect(cornerRadius: AppConstants.Layout.smallCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!file.isConnected)
    }
}

/// At the end of a line: a check when it was watched or how much is left, the quality and the size.
struct LibraryFileFacts: View {
    let file: LibraryFile
    let episode: LibraryEpisode?

    var body: some View {
        HStack(spacing: 14) {
            if file.isDownloading {
                Text("Downloading \(Int((LibraryModel.shared.progress[file.path] ?? 0) * 100))%")
            } else if file.isIncomplete {
                Text("Incomplete").help("Its torrent was removed before it had all of it")
            } else if let left = episode?.timeLeft {
                Text(left)
            } else if episode?.isPlayed == true {
                Image(systemName: "checkmark").imageScale(.small).accessibilityLabel("Watched")
            }
            if let quality = file.quality { Text(quality) }
            // In a column, whatever the size.
            Text(file.size.formatted(.byteCount(style: .file))).frame(minWidth: 62, alignment: .trailing)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .fixedSize()
    }
}
