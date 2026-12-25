//
//  LibraryList.swift
//  BocchiPlayer
//
//  What the Library's pages show and do, apart from drawing it: order, filter, which episode comes
//  next, and playing a file.
//

import Foundation
import KitaCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

enum LibraryLayout: String, CaseIterable, Identifiable {
    case posters, list

    var id: Self { self }
    var label: String { self == .posters ? "Posters" : "List" }
    var systemImage: String { self == .posters ? "square.grid.2x2" : "list.bullet" }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case added, title, size

    var id: Self { self }
    var label: String {
        switch self {
        case .added: return "Date Added"
        case .title: return "Title"
        case .size: return "Size"
        }
    }

    /// Newest and largest first; titles from A.
    func sorted(_ anime: [LibraryAnime], language: TitleLanguage) -> [LibraryAnime] {
        // Each key once: titles and sizes are worked out from the files.
        let titled = anime.map { (anime: $0, title: $0.title(language), number: self == .size ? Double($0.size) : $0.added.timeIntervalSinceReferenceDate) }
        return titled.sorted { a, b in
            if self != .title, a.number != b.number { return a.number > b.number }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }.map(\.anime)
    }
}

extension LibraryAnime {
    /// The entry, or a stand-in with the name its files give until AniList has answered.
    var shownMedia: ALMedia {
        media ?? ALMedia(id: id, title: ALTitle(romaji: files.first.flatMap { FileName(path: $0.name).title } ?? "Unknown Anime"))
    }

    func title(_ language: TitleLanguage) -> String { shownMedia.title.display(language) }

    /// "10 ep · 3.6 GB"
    var summary: String {
        guard isConnected else { return "Not connected" }
        let size = size.formatted(.byteCount(style: .file))
        guard !shownMedia.isMovie, episodeCount > 0 else { return size }
        return "\(episodeCount) ep · \(size)"
    }

    /// "10 episodes · 3.6 GB"
    var longSummary: String {
        let size = size.formatted(.byteCount(style: .file)) + (isConnected ? "" : " · Not connected")
        guard !shownMedia.isMovie, episodeCount > 0 else { return size }
        return "\(episodeCount) \(episodeCount == 1 ? "episode" : "episodes") · \(size)"
    }

    /// "TV · 2026 · Drama, Mystery"
    var facts: String {
        let media = shownMedia
        let year = media.seasonYear ?? media.startDate?.year
        let genres = (media.genres ?? []).prefix(3).joined(separator: ", ")
        let parts: [String?] = [AniListMapper.formatLabel(media.format), year.map { String($0) }, genres.isEmpty ? nil : genres]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// "Play Episode 9", or "Resume Episode 9" for one left in the middle.
    func playTitle(_ file: LibraryFile, _ episodes: [Int: MediaItem]) -> String {
        let verb = file.episode.flatMap { episodes[$0]?.timeLeft } == nil ? "Play" : "Resume"
        guard let episode = file.episode, !shownMedia.isMovie else { return verb }
        return "\(verb) Episode \(episode)"
    }

    func matches(_ filter: String) -> Bool {
        filter.isEmpty || (shownMedia.title.all + (shownMedia.synonyms ?? [])).contains { $0.localizedStandardContains(filter) }
    }

    /// What Play plays: the episode last left in the middle, else the first on disk not watched, else the first.
    func nextFile(_ episodes: [Int: MediaItem]) -> LibraryFile? {
        let playable = files.filter { $0.isConnected && !$0.isIncomplete && $0.episode != nil }
        func item(_ file: LibraryFile) -> MediaItem? { file.episode.flatMap { episodes[$0] } }
        let started = playable.filter { (item($0)?.resumePositionSeconds ?? 0) > WatchHistory.viewingThreshold && item($0)?.isPlayed == false }
        return started.max { (item($0)?.lastPlayedDate ?? .distantPast) < (item($1)?.lastPlayedDate ?? .distantPast) }
            ?? playable.first { item($0)?.isPlayed == false } ?? playable.first
    }

    /// The part of a long list to show first: `count` files with `next` near its start, one watched before it.
    static func window(of files: [LibraryFile], around next: LibraryFile?, count: Int) -> ArraySlice<LibraryFile> {
        guard files.count > count else { return files[...] }
        let index = next.flatMap { files.firstIndex(of: $0) } ?? 0
        let start = min(max(index - 1, 0), files.count - count)
        return files[start..<(start + count)]
    }
}

/// The page of one anime's files, among the detail pages: `library:<AniList id>`.
enum LibraryRoute {
    static func item(_ mediaId: Int) -> MediaItem { MediaItem(id: "library:\(mediaId)", title: "", kind: .series) }

    static func mediaId(_ itemId: String) -> Int? {
        itemId.hasPrefix("library:") ? Int(itemId.dropFirst("library:".count)) : nil
    }
}

/// What the Library shows about an anime besides its files.
struct LibraryDetails {
    var overview: String?
    /// By number, with titles, pictures and how far they were watched.
    var episodes: [Int: MediaItem] = [:]
}

@MainActor
enum LibraryActions {
    /// Offline, as last known.
    /// - Parameter limit: How long to wait for ani.zip, when something is held up by it.
    static func details(of media: ALMedia, waitingAtMost limit: Duration? = nil) async -> LibraryDetails {
        let aniZip = AnimeCatalog.shared.aniZip
        let zip = if let limit { await aniZip.data(anilistId: media.id, malId: media.idMal, waitingAtMost: limit) }
            else { await aniZip.data(anilistId: media.id, malId: media.idMal) }
        let tmdb = await TMDBMetadata.details(for: media, mappings: zip?.mappings, waitingAtMost: BocchiConstants.TMDB.wait)
        let current = AnimeCatalog.shared.cached(media.id) ?? media
        let history = WatchHistory.shared.snapshot
        let items = AniListMapper.episodes(current, zip: zip, tmdb: tmdb, language: BocchiSettings.titleLanguage, history: history)
        var episodes = Dictionary(items.compactMap { item in AnimeID(item.id)?.episode.map { ($0, item) } }, uniquingKeysWith: { a, _ in a })
        // On disk before AniList says it aired.
        for case let episode? in LibraryModel.shared.anime.first(where: { $0.id == media.id })?.files.map(\.episode) ?? [] where episodes[episode] == nil {
            episodes[episode] = standIn(for: episode, of: current, history: history)
        }
        return LibraryDetails(overview: AniListMapper.overview(current, tmdb: tmdb), episodes: episodes)
    }

    /// An episode AniList has nothing about yet, with how far it was watched.
    static func standIn(for episode: Int, of media: ALMedia, history: WatchHistory.Snapshot) -> MediaItem {
        let id = AnimeID.episode(media.id, episode).string
        let watched = history.entry(id)
        return MediaItem(id: id, title: "Episode \(episode)", kind: .episode, durationSeconds: watched?.durationSeconds ?? Double((media.duration ?? 0) * 60),
                         resumePositionSeconds: watched?.resumeSeconds ?? 0,
                         isPlayed: watched?.isPlayed == true || episode <= (media.mediaListEntry?.progress ?? 0),
                         lastPlayedDate: watched?.updatedAt, seriesName: media.title.display(BocchiSettings.titleLanguage),
                         seriesId: AnimeID.media(media.id).string, episodeNumber: episode)
    }

    /// Plays a file as its episode, with the anime's others queued, so progress and the next episode
    /// work; by itself when it is none.
    static func play(_ file: LibraryFile, media: ALMedia? = nil) {
        guard let mediaId = file.mediaId, let episode = file.episode else {
            // Nothing else could play in its place.
            guard !file.isIncomplete else { return }
            LibraryModel.shared.keepOutOfLogs(file.path)
            PlaybackManager.shared.startPlayback(item: LocalFileID(path: file.path).item)
            return
        }
        Task {
            let media = media ?? ALMedia(id: mediaId, title: ALTitle())
            // The file is here: a slow ani.zip isn't worth waiting for.
            let episodes = await details(of: media, waitingAtMost: BocchiConstants.TMDB.wait).episodes
            let item = episodes[episode] ?? standIn(for: episode, of: media, history: WatchHistory.shared.snapshot)
            // Of several files of an episode, the one asked for.
            if !file.isDownloading, !file.isIncomplete { LibraryModel.shared.playNext(file) }
            PlaybackManager.shared.startPlayback(item: item, queue: episodes.sorted { $0.key < $1.key }.map(\.value))
        }
    }

    static func showFiles(of mediaId: Int) { AppState.shared.showDetail(for: LibraryRoute.item(mediaId)) }

    #if os(macOS)
    static func showInFinder(_ files: [LibraryFile]) {
        let urls = files.filter(\.isConnected).map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    /// Asks first, always.
    static func moveToTrash(_ files: [LibraryFile], of anime: String? = nil, areWatched: Bool = false) {
        guard let question = question(for: files, of: anime, areWatched: areWatched) else { return }
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        trash(question)
    }
    #endif

    /// What to ask before those of `files` that may be deleted are; nil when none may.
    static func question(for files: [LibraryFile], of anime: String? = nil, areWatched: Bool = false) -> TrashQuestion? {
        let library = LibraryModel.shared
        let files = library.trashable(files)
        return files.isEmpty ? nil : TrashQuestion(files: files, anime: anime, areWatched: areWatched, hasTorrent: library.hasTorrent(files))
    }

    /// Once the user agreed.
    static func trash(_ question: TrashQuestion) {
        let (failed, error) = LibraryModel.shared.moveToTrash(question.files)
        guard let first = failed.first else { return }
        AppState.shared.errorMessage = (failed.count == 1 ? "“\(first.name)”" : "\(failed.count) files")
            + (question.isPermanent ? " couldn't be deleted" : " couldn't be moved to the Trash")
            + (error.map { ": \($0.localizedDescription)" } ?? ".")
    }

    /// What is asked before files go to the Trash, or for good on iOS, which has none.
    struct TrashQuestion {
        var files: [LibraryFile]
        /// The anime they are all of.
        var anime: String?
        var areWatched = false
        var hasTorrent = false
        #if os(macOS)
        var isPermanent = false
        #else
        var isPermanent = true
        #endif

        var title: String { isPermanent ? "Delete \(what)?" : "Move \(what) to the Trash?" }

        private var what: String {
            if files.count == 1, let file = files.first {
                guard let anime, let episode = file.episode else { return "“\(file.name)”" }
                return "episode \(episode) of \(anime)"
            }
            let what = "\(files.count.formatted()) \(areWatched ? "watched episodes" : "files")"
            return "\(what)\(anime.map { " of \($0)" } ?? "")"
        }

        var message: String {
            let size = files.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file))
            var parts: [String] = []
            let shows = Set(files.compactMap(\.mediaId)).count
            if anime == nil, shows > 1 { parts.append("They are from \(shows) anime.") }
            parts.append(isPermanent ? "This frees \(size) and can't be undone." : "The space (\(size)) comes back once you empty the Trash.")
            if hasTorrent { parts.append("Their torrents are removed too, and stop sharing.") }
            return parts.joined(separator: " ")
        }
    }

    static let videoTypes = [.movie] + BocchiConstants.Torrent.videoExtensions.sorted().compactMap { UTType(filenameExtension: $0) }

    #if os(macOS)
    /// File ▸ Add to Library…: videos and folders, added where they are.
    static func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = videoTypes
        panel.prompt = "Add"
        panel.message = "Choose videos or folders. They stay where they are, and new videos in a folder show up by themselves."
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
        BocchiNavigation.shared.go(to: .library)
    }
    #endif

    @discardableResult
    static func add(_ urls: [URL]) -> Bool {
        guard LibraryModel.shared.add(urls) else {
            AppState.shared.errorMessage = "None of these is a video or a folder."
            return false
        }
        return true
    }
}
