//
//  TouchAnimeView.swift
//  BocchiPlayer (iOS)
//
//  An anime's page: its artwork and what to play next, its episodes, and what AniList knows of it. The same
//  models as the Mac's page.
//

import SwiftUI
import Combine
import KitaCore

struct TouchAnimeView: View {
    private let route: DetailRoute
    @StateObject private var model: ItemDetailModel
    @StateObject private var anime: AnimePageModel
    @ObservedObject private var reachability = ServerReachability.shared
    @State private var size = CGSize.zero
    @State private var isScrolled = false

    init(route: DetailRoute) {
        self.route = route
        _model = StateObject(wrappedValue: ItemDetailModel(route: route, marking: ListEdits.shared.markingHooks))
        _anime = StateObject(wrappedValue: AnimePageModel(mediaId: AnimeID(route.itemId)?.mediaId))
    }

    var body: some View {
        ScrollView {
            if let item = model.item {
                VStack(alignment: .leading, spacing: 30) {
                    TouchAnimeHeader(item: item, model: model, media: anime.media, size: size)
                    AnimeEpisodes(model: model, media: anime.media, route: route)
                    CastShelf(people: item.people ?? [])
                    if let media = anime.media {
                        AnimeInfoSection(media: media) { TouchNavigation.shared.open(.browse(title: $0, SearchFilters(genres: [$0]))) }
                            .padding(.horizontal, TouchLayout.margin)
                    }
                    RelatedShelf(title: "Related", entries: anime.relations.map { ($0.node, $0.label) })
                    RelatedShelf(title: "Recommended", entries: anime.recommendations.map { ($0, nil) })
                }
                .padding(.bottom, 30)
            }
        }
        .ignoresSafeArea(edges: .top)
        .overlay { if model.item == nil { AnimePageNote(model: model) } }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 220 } action: { _, scrolled in
            withAnimation(.easeInOut(duration: 0.2)) { isScrolled = scrolled }
        }
        .navigationTitle(isScrolled ? model.item?.title ?? "" : "")
        .toolbarTitleDisplayMode(.inline)
        .refreshable { await refresh() }
        .task(id: reachability.isOffline) {
            async let page: Void = model.load()
            async let extra: Void = anime.load()
            _ = await (page, extra)
        }
        // This page stays below the player, unlike the Mac's.
        .onReceive(AppState.shared.$watchStateRevision.dropFirst()) { _ in Task { await model.watchStateChanged() } }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged)) { note in
            guard let id = note.object as? Int, id == anime.mediaId else { return }
            anime.refreshFromCatalog()
            Task { await model.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeDataChanged)) { note in
            guard let id = note.object as? Int, id == anime.mediaId else { return }
            Task { await model.load() }
        }
        .modifier(MarkConfirmation(model: model))
    }

    /// AniList first, so the episodes are built from its answer.
    private func refresh() async {
        await anime.load(policy: .refresh)
        await model.load()
        if let media = anime.media { await AnimeServer.renewDetails(of: media) }
        await model.load()
    }
}

/// While a page has nothing to show.
struct AnimePageNote: View {
    @ObservedObject var model: ItemDetailModel

    var body: some View {
        if model.loadFailed {
            ContentUnavailableView {
                Label(model.isUnavailableOffline ? "Not available offline" : "Couldn't load this anime",
                      systemImage: model.isUnavailableOffline ? "wifi.slash" : "exclamationmark.triangle")
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
        } else {
            DelayedLoadingIndicator()
        }
    }
}

/// Asks before a mark that would undo more than it says.
struct MarkConfirmation: ViewModifier {
    @ObservedObject var model: ItemDetailModel

    func body(content: Content) -> some View {
        content.alert(model.pendingMark?.played == true ? "Mark as Watched?" : "Mark as Unwatched?", item: $model.pendingMark) { pending in
            Button(pending.played ? "Mark as Watched" : "Mark as Unwatched", role: .destructive) { model.confirm(pending) }
            if pending.item.resumePositionSeconds > 0 {
                // Often what was meant: the episode only had to stop offering to resume.
                Button("Only Clear Resume Point") { model.clearResumePoint(of: pending.item) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.warning)
        }
    }
}

/// Entries AniList names next to an anime.
private struct RelatedShelf: View {
    let title: String
    let entries: [(summary: ALMediaSummary, label: String?)]
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !entries.isEmpty {
            TouchShelf(title: title) {
                ForEach(entries, id: \.summary.id) { entry in
                    let summary = entry.summary
                    Button { BocchiNavigation.shared.show(mediaId: summary.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Color.clear
                                .aspectRatio(2 / 3, contentMode: .fit)
                                .overlay {
                                    CachedImage(AnimeArtwork.request(id: summary.id, kind: "cover", url: summary.coverImage?.best, width: 400)) { phase in
                                        if let image = phase.image {
                                            image.resizable().scaledToFill()
                                        } else {
                                            Color(hex: summary.coverImage?.color) ?? Color(.secondarySystemBackground)
                                        }
                                    }
                                }
                                .clipShape(.rect(cornerRadius: TouchLayout.radius))
                                .padding(.bottom, 4)
                            VStack(alignment: .leading, spacing: 2) {
                                if let label = entry.label { Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.tint).lineLimit(1) }
                                Text(summary.title?.display(titleLanguage) ?? "").font(.caption.weight(.medium)).lineLimit(2)
                                Text([AniListMapper.formatLabel(summary.format), summary.seasonYear.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .modifier(ReservedLines(lines: (entries.contains { $0.label != nil } ? [(.caption2, 1)] : []) + [(.caption, 2), (.caption2, 1)]))
                        }
                        .multilineTextAlignment(.leading)
                        .frame(width: 112 * TouchLayout.scale(typeSize))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct CastShelf: View {
    let people: [MediaPerson]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !people.isEmpty {
            TouchShelf(title: "Cast and Crew") {
                ForEach(people) { person in
                    VStack(spacing: 3) {
                        CachedImage(Artwork.request(person, width: AppConstants.Images.castPhotoWidth)) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else {
                                Rectangle().fill(.quaternary).overlay(Image(systemName: "person.fill").foregroundStyle(.tertiary))
                            }
                        }
                        .frame(width: 76, height: 76)
                        .clipShape(.circle)
                        .padding(.bottom, 4)
                        VStack(spacing: 2) {
                            Text(person.name).font(.caption.weight(.medium))
                            if let credit = person.credit { Text(credit).font(.caption2).foregroundStyle(.secondary) }
                        }
                        .modifier(ReservedLines(lines: [(.caption, typeSize.isAccessibilitySize ? 3 : 2), (.caption2, typeSize.isAccessibilitySize ? 3 : 2)],
                                                alignment: .top))
                    }
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .multilineTextAlignment(.center)
                    .frame(width: 96 * TouchLayout.scale(typeSize))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
