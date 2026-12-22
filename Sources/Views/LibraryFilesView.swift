//
//  LibraryFilesView.swift
//  BocchiPlayer
//
//  One anime's files, opened from its poster in the Library: every episode on disk with its picture,
//  latest first.
//

import SwiftUI
import KitaCore

struct LibraryFilesView: View {
    let mediaId: Int
    @ObservedObject private var appState = AppState.shared
    @Environment(\.isPageCovered) private var isCovered
    @Environment(\.pageLeadingSafeArea) private var leadingSafeArea
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var episodes: [Int: MediaItem] = [:]
    private let library = LibraryModel.shared

    var body: some View {
        let anime = library.anime.first { $0.id == mediaId }
        QuietScrollView {
            if let anime {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header(anime).padding(.bottom, 20)
                    ForEach(Self.latestFirst(anime.files)) { file in
                        LibraryFileRow(file: file, episode: file.episode.flatMap { episodes[$0] }, media: anime.shownMedia)
                    }
                }
                .padding(AppConstants.Layout.contentPadding)
                .loadsEpisodes(of: anime, into: $episodes)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).padding(.leading, -leadingSafeArea).ignoresSafeArea())
        .navigationTitle(anime?.title(titleLanguage) ?? "Library")
        // The header has it.
        .toolbar(removing: .title)
        .toolbar {
            if !isCovered {
                ToolbarItem(placement: .navigation) {
                    Button { appState.closeDetail() } label: { Label("Back", systemImage: "chevron.backward") }
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back")
                }
            }
        }
        // Its last file is gone, or belongs to another anime now.
        .onChange(of: anime == nil) { _, isGone in if isGone, !isCovered { appState.closeDetail() } }
    }

    /// Two files of an episode stay together; extras come last.
    static func latestFirst(_ files: [LibraryFile]) -> [LibraryFile] {
        files.filter { $0.episode != nil }.reversed() + files.filter { $0.episode == nil }
    }

    private func header(_ anime: LibraryAnime) -> some View {
        HStack(alignment: .center, spacing: 20) {
            AnimeCover(media: anime.shownMedia)
                .frame(width: 110, height: 165)
                .clipShape(.rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))
                .opacity(anime.isConnected ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 6) {
                Text(anime.title(titleLanguage)).font(.title.bold()).lineLimit(2)
                Text(anime.longSummary).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if let next = anime.nextFile(episodes) {
                        Button { LibraryActions.play(next, media: anime.shownMedia) } label: {
                            Label(playTitle(next, anime), systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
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
                .padding(.top, 8)
            }
        }
    }

    private func playTitle(_ file: LibraryFile, _ anime: LibraryAnime) -> String {
        let verb = file.episode.flatMap { episodes[$0]?.timeLeft } == nil ? "Play" : "Resume"
        guard let episode = file.episode, !anime.shownMedia.isMovie else { return verb }
        return "\(verb) Episode \(episode)"
    }
}

/// An episode's picture and what it is about, with the file it is.
private struct LibraryFileRow: View {
    let file: LibraryFile
    let episode: MediaItem?
    let media: ALMedia
    @State private var isHovered = false

    private static let picture = CGSize(width: 160, height: 90)

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Button(action: play) { still }
                .buttonStyle(.plain)
                .disabled(!file.isConnected)
                .accessibilityLabel("Play \(file.title(episode, media: media))")
            VStack(alignment: .leading, spacing: 4) {
                Text(file.title(episode, media: media)).font(.headline).lineLimit(1)
                if let overview = episode?.overview {
                    Text(overview).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                LibraryFileStatus(file: file, episode: episode)
                Text([file.quality, file.size.formatted(.byteCount(style: .file))].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.callout)
            .fixedSize()
        }
        .padding(8)
        .background(.quaternary.opacity(isHovered ? 0.6 : 0), in: .rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))
        .contentShape(Rectangle())
        .opacity(file.isConnected ? 1 : 0.45)
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: play)
        .help(file.name)
        .contextMenu { LibraryFileMenu(file: file, media: media) }
    }

    private var still: some View {
        CachedImage(episode.flatMap { Artwork.request($0, .thumb, width: Self.picture.width) }) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay { if !isHovered { Image(systemName: "play.rectangle").font(.title2).foregroundStyle(.tertiary) } }
            }
        }
        .frame(width: Self.picture.width, height: Self.picture.height)
        .overlay {
            if isHovered, file.isConnected {
                Color.black.opacity(0.35)
                Image(systemName: "play.circle.fill").font(.system(size: 34)).foregroundStyle(.white)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let episode, episode.timeLeft != nil {
                Color.accentColor.frame(width: Self.picture.width * episode.resumePositionSeconds / episode.durationSeconds, height: 4)
            }
        }
        .clipShape(.rect(cornerRadius: AppConstants.Layout.smallCornerRadius, style: .continuous))
    }

    private func play() { if file.isConnected { LibraryActions.play(file, media: media) } }
}
