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
                    ContentUnavailableView("Nothing on disk", systemImage: "internaldrive",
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
            Group {
                if let media { AnimeCover(media: media) } else { Rectangle().fill(.secondary.opacity(0.15)) }
            }
            .frame(width: 110, height: 165)
            .clipShape(RoundedRectangle(cornerRadius: AppConstants.Layout.cardCornerRadius))
            .onTapGesture { if let mediaId { BocchiNavigation.shared.show(mediaId: mediaId) } }

            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.bold())
                ForEach(torrents) { row in
                    LibraryTorrent(row: row, mediaId: mediaId, media: media)
                }
            }
        }
    }
}

private struct LibraryTorrent: View {
    let row: TorrentManager.Row
    let mediaId: Int?
    let media: ALMedia?

    /// File index → the episode its name gives. Parsed once per torrent: the row changes every
    /// second while it downloads or seeds, and parsing every name each time cost the main thread.
    @State private var episodes: [Int: Int] = [:]

    private var files: [TorrentFile] {
        guard let handle = TorrentService.shared.engine.torrent(infoHash: row.hash) else { return [] }
        return TorrentService.videoFiles(in: handle.files)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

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
        VStack(alignment: .leading, spacing: 4) {
            if row.status.progress < 1 {
                ProgressView(value: row.status.progress) {
                    Text("Downloading \(Int(row.status.progress * 100))%").font(.caption)
                }
            }
            ForEach(files) { file in
                let episode = episodes[file.index]
                HStack {
                    Button { play(file, episode: episode) } label: {
                        Image(systemName: file.progress >= 1 ? "play.circle.fill" : "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(file.progress >= 1 ? "Play" : "Play while it downloads")
                    if let episode, media?.isMovie != true {
                        Text("Episode \(episode)").fontWeight(.medium)
                    }
                    Text(file.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        // Again once the torrent knows its files (or a different torrent takes this place).
        .task(id: ParseKey(hash: row.hash, fileCount: files.count)) {
            let all = TorrentService.shared.engine.torrent(infoHash: row.hash)?.files ?? []
            episodes = await Self.parseEpisodes(all, torrentName: row.name)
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
