//
//  TouchAnimeHeader.swift
//  BocchiPlayer (iOS)
//
//  The top of an anime's page: the artwork, fading into the page, the title over it, and Play with the rest
//  of the buttons below.
//

import SwiftUI
import KitaCore

struct TouchAnimeHeader: View {
    @Shown var item: MediaItem
    @ObservedObject var model: ItemDetailModel
    let media: ALMedia?
    /// The page's.
    let size: CGSize

    var body: some View {
        let focus = model.focus ?? item
        VStack(spacing: 18) {
            VStack(spacing: 10) {
                AnimeTitle(title: item.title, logo: Artwork.request(item, .logo, width: AppConstants.Images.logoWidth))
                VStack(spacing: 5) {
                    // The logo is the whole show's.
                    if let season = item.seasonName {
                        Text(season).font(.headline).foregroundStyle(.tint).multilineTextAlignment(.center)
                    }
                    AnimeFacts(item: item, media: media)
                }
            }
            VStack(spacing: 14) {
                PlayButton(model: model, focus: focus)
                if let media { AnimeActions(media: media, model: model, isPlayed: focus.isPlayed) }
            }
            .frame(maxWidth: 480)
            AnimeOverview(item: item, focus: focus)
        }
        .padding(.horizontal, TouchLayout.margin)
        .frame(maxWidth: .infinity)
        // The title over the artwork's faded end.
        .padding(.top, max(artworkHeight - 96, 0))
        .background(alignment: .top) {
            HeaderPicture(item: item, media: media, size: CGSize(width: size.width, height: artworkHeight))
                .frame(height: artworkHeight)
                .modifier(ReachesSides())
        }
    }

    /// On an upright phone it has room for a tall picture's characters above the title.
    private var artworkHeight: CGFloat { min(max(size.width * (size.width < 600 ? 1.2 : 0.95), 320), size.height * 0.62) }
}

/// A tall picture where there is the room, else, or without one, the backdrop. Until it is known which, there is a plain
/// colour, and what comes then stays: a better one is there the next time. An older season has its cover meanwhile, as its
/// tall picture is the same artwork, only sharper.
private struct HeaderPicture: View {
    @Shown var item: MediaItem
    let media: ALMedia?
    let size: CGSize
    /// Nil until it is known.
    @State private var found: String??
    @State private var startsWithCover = false

    var body: some View {
        let id = AnimeID(item.id)?.mediaId
        let isTall = TouchLayout.isTall(size)
        // Known for the first frame when the banner or an earlier visit asked.
        let tall = found ?? id.flatMap { TallPictures.shared.inMemory($0) }
        let wide = Artwork.request(item, .backdrop, width: size.width)
        let picture = if isTall, let id, let url = tall ?? nil { AnimeArtwork.tall(url, of: id) } else { ArtworkRequest?.none }
        let isKnown = !isTall || tall != nil
        AnimeBackdrop(request: isKnown ? picture ?? wide : nil,
                      fallback: !isKnown ? nil : picture == nil ? Artwork.request(item, .thumb, width: size.width) : wide,
                      isTall: picture != nil, cover: isTall && startsWithCover ? media.flatMap { AnimeCover.request($0, width: TouchLayout.coverWidth) } : nil,
                      tint: Color(hex: media?.coverImage?.color))
            .task(id: [media?.id ?? 0, media?.relations == nil ? 0 : 1, isTall ? 1 : 0]) {
                guard isTall else { return }
                if found == nil, let tall { found = .some(tall) }
                // The rest of the anime may never come without a network.
                var isSettled = false
                if let media { isSettled = await TallPictures.shared.isSettled(for: media) }
                if !isSettled { try? await Task.sleep(for: .seconds(2)) }
                guard !Task.isCancelled else { return }
                guard let media else { return found = found ?? .some(nil) }
                if found == nil { startsWithCover = await TallPictures.shared.startsWithCover(media) }
                let address = await TallPictures.shared.address(for: media)
                // Not another picture in place of the cover when it takes too long.
                if !Task.isCancelled, found == nil { found = .some(address ?? (startsWithCover ? media.coverImage?.best : nil)) }
            }
    }
}

private struct AnimeBackdrop: View {
    let request: ArtworkRequest?
    /// Shown when that one can't be loaded.
    let fallback: ArtworkRequest?
    /// Tall ones have the faces at the top.
    let isTall: Bool
    /// Behind the picture, until that is there.
    let cover: ArtworkRequest?
    let tint: Color?

    private var colour: Color { (tint ?? .gray).opacity(0.5) }

    var body: some View {
        Color.clear
            .overlay(alignment: .top) {
                if let cover { CachedImage(cover) { FadingImage(image: $0.image) } }
            }
            .overlay(alignment: isTall ? .top : .center) {
                CachedImage(request) { phase in
                    if phase.image == nil, case .failure = phase, let fallback, fallback != request {
                        CachedImage(fallback) { FadingImage(image: $0.image) }
                    } else {
                        FadingImage(image: phase.image)
                    }
                }
                // Another request is another picture.
                .id(request)
            }
            .background(colour)
            .clipped()
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: Color(.systemBackground).opacity(0.7), location: 0.75),
                                       .init(color: Color(.systemBackground), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            // Pulled down, the artwork grows rather than coming off the top.
            .visualEffect { artwork, page in
                let pulled = max(page.frame(in: .scrollView).minY, 0)
                return artwork.scaleEffect(1 + pulled / max(page.size.height, 1), anchor: .bottom)
            }
            .accessibilityHidden(true)
    }
}

/// Comes in softly, unless it is there from the start.
private struct FadingImage: View {
    let image: Image?

    var body: some View {
        ZStack {
            if let image { image.resizable().scaledToFill().transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.25), value: image != nil)
    }
}

/// The title as its logo, or as text without one.
private struct AnimeTitle: View {
    let title: String
    let logo: ArtworkRequest?

    var body: some View {
        CachedImage(logo) { phase in
            if let image = phase.image {
                LogoImage(image, of: logo)
                    .frame(maxWidth: 280, maxHeight: 96)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 2)
                    .accessibilityLabel(title)
            } else {
                Text(title)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
            }
        }
        .id(logo)
        .accessibilityAddTraits(.isHeader)
    }
}

/// "TV · 2022 · 12 episodes · ★ 8.7"
private struct AnimeFacts: View {
    @Shown var item: MediaItem
    let media: ALMedia?

    var body: some View {
        Text(facts.joined(separator: "  ·  "))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    private var facts: [String] {
        guard let media else { return [item.year.map(String.init)].compactMap { $0 } }
        let episodes = media.isMovie ? media.duration.map { "\($0) min" } : media.episodes.map { "\($0) episode\($0 == 1 ? "" : "s")" }
        let score = media.averageScore.map { "★ \((Double($0) / 10).formatted(.number.precision(.fractionLength(1))))" }
        return [AniListMapper.formatLabel(media.format), (media.seasonYear ?? item.year).map(String.init), episodes, score].compactMap { $0 }
    }
}

private struct PlayButton: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: ItemDetailModel
    @Shown var focus: MediaItem

    var body: some View {
        Button(action: model.play) {
            VStack(spacing: 1) {
                Label(label, systemImage: "play.fill").font(.headline)
                if focus.kind == .episode, !focus.title.isEmpty, focus.title != "Episode \(focus.episodeNumber ?? 0)" {
                    Text(focus.title).font(.caption).opacity(0.85).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 34)
            .overlay(alignment: .bottom) {
                if focus.resumePercentage > 0, model.canResume {
                    ProgressView(value: focus.resumePercentage).tint(.white).offset(y: 5).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.glassProminent)
        // Several lines of large text don't fit into a capsule's round ends.
        .buttonBorderShape(typeSize.isAccessibilitySize ? .roundedRectangle(radius: 28) : .capsule)
        .controlSize(.large)
        .disabled(!model.canPlay)
    }

    /// "Play Episode 5", "Resume Episode 5 · 12m left"
    private var label: String {
        guard focus.kind == .episode, let number = focus.episodeNumber else { return model.playLabel }
        guard model.canResume else { return "Play Episode \(number)" }
        return ["Resume Episode \(number)", focus.timeLeft].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The list it is in, the rating, the episode's mark, and where the video comes from.
private struct AnimeActions: View {
    let media: ALMedia
    @ObservedObject var model: ItemDetailModel
    let isPlayed: Bool
    @ObservedObject private var streams = StreamProviderStore.shared
    @ObservedObject private var picker = TorrentPickerPresenter.shared
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.scoreFormat) private var scoreFormat
    @State private var isRating = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if !isGuest {
                let entry = media.mediaListEntry
                Menu { AnimeListMenu(media: media) } label: {
                    ActionLabel(title: entry?.status?.label ?? "Add to List", symbol: entry?.status?.systemImage ?? "plus")
                }
                Button { isRating = true } label: {
                    let score = AnimePosterCard.userScore(media, isGuest: false)
                    ActionLabel(title: score.map(scoreFormat.formatted) ?? "Rate", symbol: score == nil ? "star" : "star.fill",
                                tint: score == nil ? nil : .userRating)
                }
                .popover(isPresented: $isRating) {
                    TouchRatingEditor(media: media, format: scoreFormat).presentationCompactAdaptation(.popover)
                }
            }
            if model.canPlay {
                Button(action: model.togglePlayed) {
                    ActionLabel(title: isPlayed ? "Watched" : "Mark Watched", symbol: isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                                tint: isPlayed ? .green : nil)
                }
            }
            Menu {
                let episode = model.selectedEpisode?.episodeNumber ?? 1
                Button("Choose Torrent…", systemImage: "arrow.down.circle") { TorrentPickerPresenter.shared.choose(media: media, episode: episode) }
                Button("Choose Stream…", systemImage: "play.tv") { StreamPickerPresenter.shared.choose(media: media, episode: episode) }
                    .disabled(streams.enabledStreamingProviders.isEmpty)
                Divider()
                Button("Keep on Disk…", systemImage: "square.and.arrow.down") { KeepOnDisk.start(media) }.disabled(picker.isSearching)
                CopyAllButton(media: media)
            } label: {
                ActionLabel(title: "Sources", symbol: "square.stack.3d.down.right")
            }
            .disabled(media.playableEpisodeCount == 0)
            OnDiskAction(media: media)
        }
        .buttonStyle(.plain)
    }
}

/// For the episodes that are on the user's Mac and not here.
private struct CopyAllButton: View {
    let media: ALMedia

    var body: some View {
        let files = MacCopying.files(of: media)
        if !files.isEmpty {
            Button { MacCopying.start(files) } label: {
                Label(files.count == 1 ? "Copy from Mac" : "Copy \(files.count) Episodes from Mac", systemImage: "macbook.and.iphone")
                Text(files.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file)))
            }
        }
    }
}

/// How far Keep on Disk is, then what is on disk. Leads to the files.
private struct OnDiskAction: View {
    let media: ALMedia
    private let downloads = ShownDownloads.shared
    private let library = LibraryModel.shared

    var body: some View {
        let count = library.episodesOnDisk(of: media.id)
        if let download = downloads.anime[media.id] {
            Button { if count > 0 { LibraryActions.showFiles(of: media.id) } else { TouchNavigation.shared.showTorrents() } } label: {
                ActionLabel(title: download.label) { DownloadRing(download: download) }
            }
            .accessibilityLabel("Keep on Disk")
            .accessibilityValue(download.label)
        } else if count > 0 {
            let isAll = count >= media.playableEpisodeCount
            Button { LibraryActions.showFiles(of: media.id) } label: {
                ActionLabel(title: isAll ? "On Disk" : "\(count) on Disk", symbol: isAll ? "arrow.down.circle.fill" : "arrow.down.circle.dotted", tint: .accentColor)
            }
            .accessibilityHint("Shows the files")
        }
    }
}

private struct DownloadRing: View {
    let download: AnimeDownload
    @ScaledMetric(relativeTo: .title3) private var size = 23.0

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 3)
            Circle().trim(from: 0, to: Double(download.percent ?? 0) / 100)
                .stroke(download.state == .downloading ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), style: .init(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.3), value: download.percent)
            Image(systemName: symbol).font(.system(size: size * 0.43, weight: .bold))
                .foregroundStyle(download.state == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        }
        .frame(width: size, height: size)
    }

    private var symbol: String {
        switch download.state {
        case .downloading: "arrow.down"
        case .waiting(.wifi): "wifi"
        case .waiting(.connection): "wifi.slash"
        case .waiting(.mac): "macbook"
        case .failed: "exclamationmark"
        case .paused: "pause.fill"
        }
    }
}

private extension AnimeDownload {
    var label: String {
        switch state {
        case .downloading: percent.map { "\($0)%" } ?? "Starting…"
        case .waiting(.wifi): "Needs Wi-Fi"
        case .waiting(.connection): "No Connection"
        case .waiting(.mac): "Needs Mac"
        case .failed: "Stopped"
        case .paused: "Paused"
        }
    }
}

private struct ActionLabel<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: Icon
    @ScaledMetric(relativeTo: .title3) private var iconHeight = 26.0

    var body: some View {
        VStack(spacing: 5) {
            icon.frame(height: iconHeight)
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(.rect)
    }
}

private struct ActionSymbol: View {
    let name: String
    let tint: Color?

    var body: some View {
        Image(systemName: name)
            .font(.title3)
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
    }
}

extension ActionLabel where Icon == ActionSymbol {
    init(title: String, symbol: String, tint: Color? = nil) {
        self.init(title: title) { ActionSymbol(name: symbol, tint: tint) }
    }
}

/// Of the episode Play plays, or of the anime.
private struct AnimeOverview: View {
    @Shown var item: MediaItem
    @Shown var focus: MediaItem
    @State private var isExpanded = false

    var body: some View {
        if let text = item.overview?.isEmpty == false ? item.overview : focus.overview, !text.isEmpty {
            Button { withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() } } label: {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 4)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 640, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Shows less" : "Shows more")
        }
    }
}

/// The user's rating, in the kind their AniList account uses.
private struct TouchRatingEditor: View {
    let media: ALMedia
    let format: ALScoreFormat
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Double
    @State private var saved: Double

    init(media: ALMedia, format: ALScoreFormat) {
        self.media = media
        self.format = format
        let score = format.normalized(media.mediaListEntry?.score ?? 0)
        _draft = State(initialValue: score)
        _saved = State(initialValue: score)
    }

    var body: some View {
        VStack(spacing: 14) {
            if draft > 0 {
                UserRatingBadge(score: draft, format: format).font(.title3.weight(.semibold))
            } else {
                Text("Not Rated").font(.title3).foregroundStyle(.secondary)
            }
            if format.isSlider {
                Slider(value: Binding(get: { draft }, set: { draft = format.normalized($0) }), in: 0...format.maxValue, step: format.step) { editing in
                    if !editing { save() }
                }
                .accessibilityLabel("Rating")
            } else {
                HStack(spacing: 6) {
                    ForEach(1...Int(format.maxValue), id: \.self) { level in
                        Button { pick(Double(level)) } label: { LevelIcon(level: level, picked: Int(draft.rounded()), format: format) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(format == .point3 ? SmileyRatingIcon.label(level: level) : "\(level) star\(level == 1 ? "" : "s")")
                            .accessibilityAddTraits(Int(draft.rounded()) == level ? .isSelected : [])
                    }
                }
            }
            if saved > 0 { Button("Clear Rating") { pick(0) }.font(.subheadline) }
        }
        .padding(20)
        .frame(width: 280)
        .onDisappear(perform: save)
    }

    private func pick(_ score: Double) {
        draft = score
        save()
        dismiss()
    }

    private func save() {
        guard draft != saved else { return }
        saved = draft
        ListActions.setScore(draft, format: format, for: media)
    }
}

private struct LevelIcon: View {
    let level: Int
    let picked: Int
    let format: ALScoreFormat

    var body: some View {
        Group {
            if format == .point3 {
                SmileyRatingIcon(level: level, size: 32).foregroundStyle(level == picked ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
            } else {
                Image(systemName: level <= picked ? "star.fill" : "star").font(.title2)
                    .foregroundStyle(level <= picked ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(.rect)
    }
}
