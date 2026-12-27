//
//  TouchEpisodes.swift
//  BocchiPlayer (iOS)
//
//  An anime's episodes: a row on its page, at the one to watch next, and all of them on a page of their own.
//

import SwiftUI
import Combine
import KitaCore

struct AnimeEpisodes: View {
    @ObservedObject var model: ItemDetailModel
    let media: ALMedia?
    let route: DetailRoute
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var position = ScrollPosition(idType: String.self)

    var body: some View {
        if model.isSeries, !model.episodes.isEmpty {
            TouchShelf(title: "Episodes", onShowAll: { TouchNavigation.shared.open(.episodes(route)) }) {
                ForEach(model.visibleEpisodes) { episode in
                    EpisodeCard(episode: episode, width: TouchLayout.episodeWidth(sizeClass, typeSize)) { model.play(episodeId: episode.id) }
                        .contextMenu { EpisodeMenu(episode: episode, model: model, media: media) }
                }
            }
            .scrollPosition($position, anchor: .leading)
            .onChange(of: model.selectedEpisodeId, initial: true) { _, id in
                if let id { position.scrollTo(id: id, anchor: .leading) }
            }
        } else if model.isSeries, let media, media.playableEpisodeCount == 0 {
            NotYetAiredNote(media: media).padding(.horizontal, TouchLayout.margin)
        }
    }
}

private struct EpisodeCard: View {
    @Shown var episode: MediaItem
    let width: CGFloat
    let play: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 7) {
                EpisodePicture(item: episode)
                    // Watched ones step back.
                    .opacity(episode.isPlayed ? 0.6 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(episode.numberedTitle).font(.footnote.weight(.medium))
                    EpisodeLine(id: episode.id, text: episode.timeLeft ?? (episode.durationSeconds > 0 ? episode.formattedDuration : " "))
                }
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .multilineTextAlignment(.leading)
                .modifier(ReservedLines(lines: typeSize.isAccessibilitySize ? [(.footnote, 2), (.caption, 2)] : [(.footnote, 1), (.caption, 1)]))
            }
            .frame(width: width)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays the episode")
    }
}

/// How long it is, and whether it plays without the network, or from the user's Mac.
private struct EpisodeLine: View {
    let id: String
    let text: String?

    var body: some View {
        let isOnDisk = !LibraryModel.shared.files(for: id).isEmpty
        let copied = isOnDisk ? nil : MacCopying.percent(id)
        let isOnMac = !isOnDisk && copied == nil && MacLibrary.shared.contains(id)
        if isOnDisk || isOnMac || copied != nil || text != nil {
            HStack(spacing: 4) {
                if isOnDisk { Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint).accessibilityLabel("On disk") }
                if isOnMac { Image(systemName: "macbook").foregroundStyle(.tint).accessibilityLabel("On your Mac") }
                if let copied {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.tint).accessibilityHidden(true)
                    Text(text == nil ? "\(copied)%" : "\(copied)% ·").monospacedDigit().accessibilityLabel("Copying from your Mac, \(copied) percent")
                }
                if let text { Text(text) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private extension MediaItem {
    /// "5. The Title", or "Episode 5" without one.
    var numberedTitle: String {
        guard let episodeNumber else { return title }
        return title.isEmpty || title == "Episode \(episodeNumber)" ? "Episode \(episodeNumber)" : "\(episodeNumber). \(title)"
    }
}

private struct CopyEpisodeButton: View {
    let id: String

    var body: some View {
        if MacCopying.percent(id) != nil {
            Button("Stop Copying", systemImage: "xmark.circle") { MacCopying.stop(id) }
        } else if LibraryModel.shared.files(for: id).isEmpty, let file = MacLibrary.shared.sharedFile(for: id) {
            Button { MacCopying.start([file]) } label: {
                Label("Copy from Mac", systemImage: "macbook.and.iphone")
                Text(file.size.formatted(.byteCount(style: .file)))
            }
        }
    }
}

private struct EpisodeMenu: View {
    @Shown var episode: MediaItem
    let model: ItemDetailModel
    let media: ALMedia?

    var body: some View {
        Button("Play", systemImage: "play") { model.play(episodeId: episode.id) }
        Button(episode.isPlayed ? "Mark as Unwatched" : "Mark as Watched", systemImage: "checkmark.circle") {
            model.select(episode.id)
            model.togglePlayed()
        }
        if episode.resumePercentage > 0 {
            Button("Clear Resume Point", systemImage: "arrow.counterclockwise") { model.clearResumePoint(of: episode) }
        }
        CopyEpisodeButton(id: episode.id)
        if let media, let number = episode.episodeNumber {
            Section {
                Button("Choose Torrent…", systemImage: "arrow.down.circle") { TorrentPickerPresenter.shared.choose(media: media, episode: number) }
                if !StreamProviderStore.shared.enabledStreamingProviders.isEmpty {
                    Button("Choose Stream…", systemImage: "play.tv") { StreamPickerPresenter.shared.choose(media: media, episode: number) }
                }
            }
        }
    }
}

struct TouchEpisodesView: View {
    @StateObject private var model: ItemDetailModel
    private let mediaId: Int?

    init(route: DetailRoute) {
        mediaId = AnimeID(route.itemId)?.mediaId
        _model = StateObject(wrappedValue: ItemDetailModel(route: route, marking: ListEdits.shared.markingHooks))
    }

    var body: some View {
        ScrollViewReader { list in
            List(model.visibleEpisodes) { episode in
                Button { model.play(episodeId: episode.id) } label: {
                    EpisodeRow(episode: episode)
                }
                .buttonStyle(.plain)
                .contextMenu { EpisodeMenu(episode: episode, model: model, media: mediaId.flatMap { AnimeCatalog.shared.inMemory($0) }) }
                .swipeActions(edge: .leading) {
                    Button(episode.isPlayed ? "Unwatched" : "Watched", systemImage: "checkmark") {
                        model.select(episode.id)
                        model.togglePlayed()
                    }
                    .tint(.green)
                }
            }
            .listStyle(.plain)
            .onChange(of: model.isFilled, initial: true) { _, isFilled in
                if isFilled, let id = model.selectedEpisodeId { list.scrollTo(id, anchor: .center) }
            }
        }
        .overlay { if model.item == nil { AnimePageNote(model: model) } }
        .navigationTitle(model.item?.title ?? "Episodes")
        .toolbarTitleDisplayMode(.inline)
        .task { await model.load() }
        .onReceive(AppState.shared.$watchStateRevision.dropFirst()) { _ in Task { await model.watchStateChanged() } }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged)) { note in
            if let id = note.object as? Int, id == mediaId { Task { await model.load() } }
        }
        // TMDB or ani.zip took longer than a page waits.
        .onReceive(NotificationCenter.default.publisher(for: .animeDataChanged)) { note in
            if let id = note.object as? Int, id == mediaId { Task { await model.load() } }
        }
        .modifier(MarkConfirmation(model: model))
    }
}

private struct EpisodeRow: View {
    @Shown var episode: MediaItem
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        AdaptiveLine(alignment: .top) {
            EpisodePicture(item: episode)
                .frame(width: 136 * TouchLayout.scale(typeSize))
                .opacity(episode.isPlayed ? 0.6 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.numberedTitle).font(.subheadline.weight(.medium)).lineLimit(2)
                EpisodeLine(id: episode.id, text: episode.timeLeft ?? (episode.durationSeconds > 0 ? episode.formattedDuration : nil))
                if let overview = episode.overview, !overview.isEmpty {
                    Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays the episode")
    }
}
