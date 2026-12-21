//
//  TorrentLibraryView.swift
//  BocchiPlayer
//
//  The Library: what is on disk (finished torrents, and ones kept on disk), by anime, each episode
//  playable offline. Playing goes through the anime's page as usual, which finds the file here.
//

import SwiftUI
import KitaCore
import TorrentKit

struct TorrentLibraryView: View {
    @ObservedObject private var manager = TorrentManager.shared
    @ObservedObject private var library = TorrentLibrary.shared
    @ObservedObject private var settings = BocchiSettings.shared

    private struct Group: Identifiable {
        var id: String
        var mediaId: Int?
        var title: String
        var media: ALMedia?
        var torrents: [TorrentManager.Row]
    }

    private var groups: [Group] {
        let onDisk = manager.rows.filter { $0.keep || $0.status.progress >= 1 }
        var byMedia: [String: Group] = [:]
        for row in onDisk {
            let key = row.mediaId.map { "al:\($0)" } ?? row.hash
            let media = row.mediaId.flatMap { AnimeCatalog.shared.cached($0) }
            var group = byMedia[key] ?? Group(id: key, mediaId: row.mediaId,
                                             title: media?.title.display(settings.titleLanguage) ?? row.name, media: media, torrents: [])
            group.torrents.append(row)
            byMedia[key] = group
        }
        return byMedia.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        let groups = groups
        QuietScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if groups.isEmpty {
                    ContentUnavailableView("Nothing on Disk", systemImage: "internaldrive",
                                           description: Text("Use “Keep on Disk” on an anime's page to download a whole season, or turn on Settings ▸ Torrents ▸ Keep files to keep what you stream."))
                        .frame(maxWidth: .infinity, minHeight: 360)
                }
                ForEach(groups) { group in
                    LibraryGroup(title: group.title, media: group.media, mediaId: group.mediaId, torrents: group.torrents)
                }
            }
            .padding(AppConstants.Layout.contentPadding)
        }
        .navigationTitle("Library")
        .navigationSubtitle(groups.isEmpty ? "" : "\(groups.count.formatted()) on disk")
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .onAppear { TorrentManager.shared.start() }
    }
}

private struct LibraryGroup: View {
    let title: String
    let media: ALMedia?
    let mediaId: Int?
    let torrents: [TorrentManager.Row]

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Button(action: show) {
                Group {
                    if let media { AnimeCover(media: media) } else { placeholder }
                }
                .frame(width: 110, height: 165)
                .clipShape(.rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(mediaId == nil)
            .accessibilityLabel(title)
            .help(mediaId == nil ? "" : "Show Anime")

            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.bold()).padding(.leading, 8)
                ForEach(torrents) { row in
                    LibraryTorrent(row: row, mediaId: mediaId, media: media)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var placeholder: some View {
        Rectangle().fill(.quaternary)
            .overlay(Image(systemName: "film").font(.title2).foregroundStyle(.secondary))
    }

    private func show() {
        if let mediaId { BocchiNavigation.shared.show(mediaId: mediaId) }
    }
}

private struct LibraryTorrent: View {
    let row: TorrentManager.Row
    let mediaId: Int?
    let media: ALMedia?

    /// File index → the episode its name gives. Parsed once per torrent: the row changes every
    /// second while it downloads or seeds, and parsing every name each time cost the main thread.
    @State private var episodes: [Int: Int] = [:]

    private var files: [TorrentFile] { TorrentManager.shared.videoFiles(of: row.hash) }

    private struct ParseKey: Equatable {
        var hash: String
        var fileCount: Int
    }

    @concurrent nonisolated private static func parseEpisodes(_ files: [TorrentFile], torrentName: String) async -> [Int: Int] {
        var out: [Int: Int] = [:]
        for candidate in EpisodeFileMapper.candidates(files, torrentName: torrentName) {
            if let episode = candidate.episodes.first { out[candidate.index] = episode }
        }
        return out
    }

    var body: some View {
        let files = files
        VStack(alignment: .leading, spacing: 0) {
            if row.status.progress < 1 {
                ProgressView(value: row.status.progress) {
                    Text("Downloading \(Int(row.status.progress * 100))%").font(.caption).foregroundStyle(.secondary)
                }
                .controlSize(.small)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            }
            ForEach(files) { file in
                let episode = episodes[file.index]
                LibraryFileRow(name: file.name, episode: media?.isMovie == true ? nil : episode, size: file.size,
                               isComplete: file.progress >= 1) { play(file, episode: episode) }
                    .contextMenu {
                        Button("Play") { play(file, episode: episode) }
                        Divider()
                        if let mediaId { Button("Show Anime") { BocchiNavigation.shared.show(mediaId: mediaId) } }
                        Button("Show in Finder") { TorrentsView.showInFinder([row]) }
                    }
            }
        }
        // Again once the torrent knows its files (or a different torrent takes this place).
        .task(id: ParseKey(hash: row.hash, fileCount: files.count)) {
            episodes = await Self.parseEpisodes(files, torrentName: row.name)
        }
    }

    /// Through the anime's episodes when the file names one, so progress and next-episode work;
    /// else the file on its own.
    private func play(_ file: TorrentFile, episode: Int?) {
        if let mediaId, let episode {
            Task {
                let episodes = (try? await AppState.shared.server?.episodes(seriesId: AnimeID.media(mediaId).string, seasonId: nil)) ?? []
                if let item = episodes.first(where: { $0.episodeNumber == episode }) {
                    PlaybackManager.shared.startPlayback(item: item, queue: episodes)
                    return
                }
                BocchiRouter.shared.play(magnet: "magnet:?xt=urn:btih:\(row.hash)", fileIndex: file.index)
            }
        } else {
            BocchiRouter.shared.play(magnet: "magnet:?xt=urn:btih:\(row.hash)", fileIndex: file.index)
        }
    }
}

/// One video on disk: the play button or a double-click plays it.
private struct LibraryFileRow: View {
    let name: String
    let episode: Int?
    let size: Int64
    let isComplete: Bool
    let onPlay: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onPlay) {
                Image(systemName: "play.fill")
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isComplete ? "Play" : "Play while it downloads")
            .accessibilityLabel(episode.map { "Play Episode \($0)" } ?? "Play \(name)")
            if let episode {
                Text("Episode \(String(episode))").fixedSize()
            }
            Text(name)
                .foregroundStyle(episode == nil ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(name)
            Spacer(minLength: 12)
            Text(size.formatted(.byteCount(style: .file)))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(isHovered ? 0.6 : 0), in: .rect(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: onPlay)
    }
}
