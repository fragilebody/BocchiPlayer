//
//  LibraryView.swift
//  BocchiPlayer
//
//  The Library: the videos on disk by anime, as posters or as a list with every episode, and below them
//  those no anime was found for (`LibraryModel`).
//

import SwiftUI
import KitaCore

struct LibraryView: View {
    @ObservedObject private var navigation = BocchiNavigation.shared
    @Environment(\.isPageCovered) private var isCovered
    @Environment(\.titleLanguage) private var titleLanguage
    @AppStorage("libraryLayout") private var layout = LibraryLayout.list
    @AppStorage("librarySort") private var sort = LibrarySort.added
    @State private var filter = ""
    @State private var isDropTarget = false
    @State private var seenRefresh = BocchiNavigation.shared.refreshToken
    private let library = LibraryModel.shared

    var body: some View {
        let filter = filter.trimmingCharacters(in: .whitespaces)
        let anime = sort.sorted(library.anime.filter { $0.matches(filter) }, language: titleLanguage)
        let unidentified = library.unidentified.filter { filter.isEmpty || $0.name.localizedStandardContains(filter) }
        QuietScrollView {
            LazyVStack(alignment: .leading, spacing: layout == .list ? 40 : 28) {
                switch layout {
                case .posters:
                    if !anime.isEmpty {
                        LazyVGrid(columns: MediaGrid.columns, alignment: .leading, spacing: AppConstants.Layout.gridRowSpacing) {
                            ForEach(anime) { LibraryPosterCard(anime: $0) }
                        }
                    }
                case .list:
                    ForEach(anime) { LibraryListGroup(anime: $0) }
                }
                if !unidentified.isEmpty {
                    LibraryUnidentified(files: unidentified)
                }
                if anime.isEmpty, unidentified.isEmpty {
                    placeholder(filter).frame(maxWidth: .infinity, minHeight: 400)
                }
            }
            .padding(AppConstants.Layout.contentPadding)
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .overlay { if isDropTarget { dropHighlight } }
        .dropDestination(for: URL.self) { urls, _ in LibraryActions.add(urls) } isTargeted: { isDropTarget = $0 }
        .navigationTitle("Library")
        .navigationSubtitle(subtitle(shown: anime.count, isFiltered: !filter.isEmpty))
        .pageSearch(text: $filter, prompt: "Filter by title")
        .toolbar { if !isCovered { toolbar } }
        .onAppear { library.rebuild() }
        .onChange(of: navigation.refreshToken) { _, token in
            guard token != seenRefresh else { return }
            seenRefresh = token
            library.retryUnidentified()
        }
    }

    private func subtitle(shown: Int, isFiltered: Bool) -> String {
        if library.identifying > 0 { return "Looking up \(library.identifying.formatted()) \(library.identifying == 1 ? "title" : "titles")…" }
        let all = library.anime
        guard !all.isEmpty else { return "" }
        if isFiltered { return "\(shown.formatted()) of \(all.count.formatted()) anime" }
        let size = all.reduce(0) { $0 + $1.size } + library.unidentified.reduce(0) { $0 + $1.size }
        return "\(all.count.formatted()) anime · \(size.formatted(.byteCount(style: .file)))"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker("Layout", selection: $layout) {
                ForEach(LibraryLayout.allCases) { Label($0.label, systemImage: $0.systemImage).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Show as posters or as a list")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort")
            Button { LibraryActions.add() } label: { Label("Add to Library…", systemImage: "plus") }
                .help("Add videos or folders")
            Menu {
                Button("Library Folders…") { BocchiRouter.shared.isShowingLibraryFolders = true }
                Divider()
                let watched = library.watched(library.trashable(library.anime.flatMap(\.files)))
                Button("Move Watched Episodes to Trash…") { LibraryActions.moveToTrash(watched, areWatched: true) }
                    .disabled(watched.isEmpty)
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .help("More")
        }
    }

    @ViewBuilder
    private func placeholder(_ filter: String) -> some View {
        if !library.hasScanned {
            DelayedLoadingIndicator().controlSize(.large)
        } else if !filter.isEmpty {
            ContentUnavailableView.search(text: filter)
        } else {
            ContentUnavailableView {
                Label("Nothing on Disk", systemImage: BocchiSection.library.systemImage)
            } description: {
                Text("Episodes you keep on disk show up here. You can also add your own videos and folders, or drop them here.")
            } actions: {
                Button("Add to Library…") { LibraryActions.add() }
            }
        }
    }

    private var dropHighlight: some View {
        RoundedRectangle(cornerRadius: AppConstants.Layout.panelCornerRadius, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: AppConstants.Layout.panelCornerRadius, style: .continuous))
            .overlay {
                Label("Add to Library", systemImage: "plus")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .adaptiveGlass(in: Capsule())
            }
            .padding(8)
            .allowsHitTesting(false)
    }
}

// MARK: - Posters

/// An anime on disk: its cover, how many of its episodes weren't watched yet, and how much there is.
private struct LibraryPosterCard: View {
    let anime: LibraryAnime
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var isHovered = false

    private static let width = AppConstants.Layout.posterSize.width

    var body: some View {
        let title = anime.title(titleLanguage)
        Button { LibraryActions.showFiles(of: anime.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                AnimeCover(media: anime.shownMedia)
                    .frame(width: Self.width, height: Self.width * 1.5)
                    .clipShape(.rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if anime.unwatched > 0 {
                            Text(anime.unwatched.formatted())
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 22, minHeight: 22)
                                .background(.black.opacity(0.65), in: Capsule())
                                .padding(6)
                                .overlay { if isHovered { Color.clear.contentShape(Rectangle()).help("Not watched yet") } }
                        }
                    }
                    .hoverPop(isHovered)
                AnimeCardCaption(title: title, subtitle: anime.summary, score: nil, format: .point10, width: Self.width)
            }
            .opacity(anime.isConnected ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onHover { isOver in
            isHovered = isOver
            PagePreloader.shared.pointer(isOver: isOver, .media(anime.id))
        }
        .contextMenu { LibraryAnimeMenu(anime: anime) }
        .accessibilityLabel([title, anime.longSummary, anime.unwatched > 0 ? "\(anime.unwatched) not watched" : nil].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Right-click on an anime in the Library, and its page's More menu.
struct LibraryAnimeMenu: View {
    let anime: LibraryAnime
    var isOnPage = false

    var body: some View {
        if !isOnPage {
            Button("Show Files") { LibraryActions.showFiles(of: anime.id) }
            Button("Show Anime") { BocchiNavigation.shared.show(mediaId: anime.id) }
            Divider()
        }
        Button("Show in Finder") { LibraryActions.showInFinder(anime.files) }
            .disabled(!anime.isConnected)
        if let file = anime.files.first {
            Button("Choose Another Anime…") { BocchiRouter.shared.choosingAnime = file }
        }
        LibraryRemovalItems(files: anime.files, anime: anime)
    }
}

/// Right-click on one file.
struct LibraryFileMenu: View {
    let file: LibraryFile
    var media: ALMedia?

    var body: some View {
        Button("Play") { LibraryActions.play(file, media: media) }
            .disabled(!file.isConnected)
        if let mediaId = file.mediaId {
            Button("Show Anime") {
                if let episode = file.episode, media?.isMovie != true {
                    BocchiNavigation.shared.show(mediaId: mediaId, episode: episode)
                } else {
                    BocchiNavigation.shared.show(mediaId: mediaId)
                }
            }
        }
        Divider()
        Button("Show in Finder") { LibraryActions.showInFinder([file]) }
            .disabled(!file.isConnected)
        Button(file.mediaId == nil ? "Choose Anime…" : "Choose Another Anime…") { BocchiRouter.shared.choosingAnime = file }
        LibraryRemovalItems(files: [file], anime: LibraryModel.shared.anime.first { $0.id == file.mediaId })
    }
}

/// What can be done to get rid of files: downloads go to the Trash, the user's own are only taken off the list.
struct LibraryRemovalItems: View {
    let files: [LibraryFile]
    var anime: LibraryAnime?

    var body: some View {
        let library = LibraryModel.shared
        let title = anime.map { $0.title(BocchiSettings.titleLanguage) }
        Divider()
        if files.contains(where: \.isDownload) {
            let trashable = library.trashable(files)
            if files.count > 1 {
                let watched = library.watched(trashable)
                Button("Move Watched Episodes to Trash…") { LibraryActions.moveToTrash(watched, of: title, areWatched: true) }
                    .disabled(watched.isEmpty)
            }
            // Not while its torrent is downloading, or the drive isn't there.
            Button("Move to Trash…", role: .destructive) { LibraryActions.moveToTrash(trashable, of: title) }
                .disabled(trashable.isEmpty)
        }
        if files.contains(where: { !$0.isDownload }) {
            Button("Remove from Library") { library.removeFromLibrary(files) }
        }
    }
}

// MARK: - List

/// An anime's cover with a line for each episode on disk, or for those around the next one to watch: like
/// an album and its songs.
private struct LibraryListGroup: View {
    let anime: LibraryAnime
    @State private var details = LibraryDetails()
    @Environment(\.titleLanguage) private var titleLanguage

    private static let limit = 12

    var body: some View {
        let title = anime.title(titleLanguage)
        let shown = LibraryAnime.window(of: anime.files, around: anime.nextFile(details.episodes), count: Self.limit)
        HStack(alignment: .top, spacing: 24) {
            Button { LibraryActions.showFiles(of: anime.id) } label: {
                AnimeCover(media: anime.shownMedia)
                    .frame(width: 130, height: 195)
                    .clipShape(.rect(cornerRadius: AppConstants.Layout.cardCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.title2.bold()).lineLimit(1)
                HStack(spacing: 12) {
                    Text(anime.facts).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(anime.longSummary).monospacedDigit().fixedSize()
                }
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                .padding(.bottom, 10)
                ForEach(shown) { file in
                    Divider()
                    LibraryEpisodeLine(file: file, episode: file.episode.flatMap { details.episodes[$0] }, media: anime.shownMedia)
                }
                if shown.count < anime.files.count {
                    Divider()
                    Button("Show All \(anime.files.count.formatted()) Episodes") { LibraryActions.showFiles(of: anime.id) }
                        .buttonStyle(.link)
                        .padding(.top, 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .opacity(anime.isConnected ? 1 : 0.45)
        .preloadsPage(.media(anime.id))
        .contextMenu { LibraryAnimeMenu(anime: anime) }
        .loadsDetails(of: anime, into: $details)
    }
}

/// An episode on a line, with its picture and a line about it. The picture or a double-click plays it.
private struct LibraryEpisodeLine: View {
    let file: LibraryFile
    let episode: MediaItem?
    let media: ALMedia
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 14) {
            LibraryStill(file: file, episode: episode, size: CGSize(width: 80, height: 45), isHovered: isHovered, play: play)
                .accessibilityLabel("Play \(file.title(episode, media: media))")
            VStack(alignment: .leading, spacing: 2) {
                Text(file.title(episode, media: media)).lineLimit(1).truncationMode(file.episode == nil ? .middle : .tail)
                if let overview = episode?.overview {
                    Text(overview).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LibraryFileFacts(file: file, episode: episode)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: play)
        .help(file.name)
        .contextMenu { LibraryFileMenu(file: file, media: media) }
    }

    private func play() { if file.isConnected { LibraryActions.play(file, media: media) } }
}

/// A video no anime was found for, on a line. The play button or a double-click plays it.
private struct LibraryFileLine: View {
    let file: LibraryFile
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: play) {
                Image(systemName: "play.fill")
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!file.isConnected)
            .accessibilityLabel("Play \(file.name)")
            Text(file.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            LibraryFileFacts(file: file, episode: nil)
            Button("Choose Anime…") { BocchiRouter.shared.choosingAnime = file }
                .controlSize(.small)
                .fixedSize()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: play)
        .help(file.name)
        .contextMenu { LibraryFileMenu(file: file) }
    }

    private func play() { if file.isConnected { LibraryActions.play(file) } }
}

extension MediaItem {
    /// "12m left" for an episode left in the middle.
    var timeLeft: String? {
        guard !isPlayed, resumePositionSeconds > WatchHistory.viewingThreshold, durationSeconds > resumePositionSeconds else { return nil }
        return "\(max(1, Int(((durationSeconds - resumePositionSeconds) / 60).rounded())))m left"
    }
}

extension LibraryFile {
    /// "10. Title of the Episode"; the file's name when it is no episode.
    func title(_ item: MediaItem?, media: ALMedia?) -> String {
        guard let episode else { return name }
        if media?.isMovie == true { return media?.title.display(BocchiSettings.titleLanguage) ?? name }
        guard let item, item.title != "Episode \(episode)" else { return "Episode \(episode)" }
        return "\(episode). \(item.title)"
    }
}

// MARK: - Unidentified

private struct LibraryUnidentified: View {
    let files: [LibraryFile]
    @State private var showsAll = false

    private static let limit = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Unidentified").font(.title3.bold())
            Text("No anime was found for these. They play, but nothing about them is kept.")
                .font(.callout)
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(showsAll ? files[...] : files.prefix(Self.limit)) { file in
                    Divider()
                    LibraryFileLine(file: file).opacity(file.isConnected ? 1 : 0.45)
                }
                Divider()
            }
            .padding(.top, 4)
            if !showsAll, files.count > Self.limit {
                Button("Show All \(files.count.formatted()) Videos") { showsAll = true }
                    .buttonStyle(.link)
                    .padding(.leading, 8)
            }
        }
    }
}

// MARK: - Details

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
