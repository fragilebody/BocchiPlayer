//
//  BocchiNavigation.swift
//  BocchiPlayer
//
//  The sidebar's pages, and which one is shown: the way back from "Show All" and genre tags, and
//  what Search was last asked for.
//

import SwiftUI
import Combine
import KitaCore

/// A page of the sidebar. Each AniList list is a page of its own.
enum BocchiSection: Hashable, Identifiable {
    case home, search, schedule, history, watchlist(ALListStatus), torrents, library

    var id: Self { self }

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .schedule: return "Schedule"
        case .history: return "History"
        case .watchlist(let status): return status.label
        case .torrents: return "Torrents"
        case .library: return "Library"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .schedule: return "calendar"
        case .history: return "clock.arrow.circlepath"
        case .watchlist(let status): return status.systemImage
        case .torrents: return "arrow.up.arrow.down.circle"
        case .library: return "internaldrive"
        }
    }

    /// Whether the page has a field in its toolbar that Find can go to.
    var hasSearchField: Bool {
        switch self {
        case .search, .history, .watchlist, .library: return true
        case .home, .schedule, .torrents: return false
        }
    }

    static let watchlists: [BocchiSection] = ALListStatus.allCases.map { .watchlist($0) }

    /// The page named `name` ("schedule", "planning"); "watchlist" is its first list.
    init?(name: String) {
        let name = name.lowercased()
        let pages = [.home, .search, .schedule, .history, .torrents, .library] + Self.watchlists
        if name == "watchlist" {
            self = .watchlist(.current)
        } else if let page = pages.first(where: { $0.title.lowercased() == name }) {
            self = page
        } else {
            return nil
        }
    }
}

@MainActor
final class BocchiNavigation: ObservableObject {
    struct ReturnTarget: Equatable {
        var section: BocchiSection
        var detailPath: [DetailRoute]
        var detailSelection: [DetailRoute: String]
        var searchText: String
        var searchFilters: SearchFilters

        var helpTitle: String {
            detailPath.isEmpty ? "Back to \(section.title)" : "Back"
        }
    }

    static let shared = BocchiNavigation()

    private let appState: AppState
    private var isNavigatingProgrammatically = false
    private var serverSubscription: AnyCancellable?

    init(appState: AppState? = nil) {
        let resolved = appState ?? .shared
        self.appState = resolved
        serverSubscription = resolved.$server
            .dropFirst()
            .sink { [weak self] server in self?.accountChanged(isGuest: AppState.isGuest(server)) }
    }

    /// Another account (or none): the way back led to the last one's pages. A guest's sidebar has
    /// one Watchlist row, so that is the page left selected.
    func accountChanged(isGuest: Bool) {
        returnStack.removeAll()
        if isGuest, case .watchlist(let status) = section, status != .current { section = .watchlist(.current) }
    }

    @Published var section: BocchiSection = .home {
        didSet {
            guard section != oldValue, !isNavigatingProgrammatically else { return }
            appState.closeDetailPages()
            returnStack.removeAll()
        }
    }
    /// Places a "Show All" or genre-tag jump came from, for the Back button. Picking a page in the sidebar forgets them.
    @Published private(set) var returnStack: [ReturnTarget] = []

    var returnTo: ReturnTarget? { returnStack.last }

    /// Opens `section` from the current page, with a Back button that returns to it (including any open detail pages).
    func open(_ section: BocchiSection, configure: () -> Void = {}) {
        let current = ReturnTarget(
            section: self.section,
            detailPath: appState.detailPath,
            detailSelection: appState.detailSelection,
            searchText: searchText,
            searchFilters: searchFilters
        )
        let shouldRemember = self.section != section || !current.detailPath.isEmpty
        configure()
        isNavigatingProgrammatically = true
        self.section = section
        isNavigatingProgrammatically = false
        appState.closeDetailPages()
        if shouldRemember { returnStack.append(current) }
    }

    /// Goes to a page as the sidebar does; the page already shown drops the anime pages over it.
    func go(to section: BocchiSection) {
        if self.section == section { appState.closeDetailPages() } else { self.section = section }
    }

    /// Edit ▸ Find…: the shown page's own field, or Search.
    func find() {
        if !appState.detailPath.isEmpty || !section.hasSearchField { open(.search) }
        wantsSearchFocus = true
    }

    func goBack() {
        guard let target = returnStack.popLast() else { return }
        isNavigatingProgrammatically = true
        section = target.section
        isNavigatingProgrammatically = false
        searchText = target.searchText
        searchFilters = target.searchFilters
        appState.restoreDetailPages(target.detailPath, selection: target.detailSelection, animated: false)
    }
    /// What Search was last asked for, so the page comes back the same.
    @Published var searchText = ""
    @Published var searchFilters = SearchFilters()
    /// Set by Edit ▸ Find…; the page with a search field takes the focus and clears it.
    @Published var wantsSearchFocus = false
    /// Bumped by View ▸ Refresh: pages seeing it change ask AniList again instead of using what was kept.
    @Published private(set) var refreshToken = 0

    func refresh() { refreshToken += 1 }

    /// Opens an anime's page over the current section.
    func show(_ media: ALMedia) {
        appState.showDetail(for: AniListMapper.item(media, language: BocchiSettings.titleLanguage))
    }

    func show(mediaId: Int) {
        appState.showDetail(for: MediaItem(id: AnimeID.media(mediaId).string, title: "", kind: .series))
    }

    /// Opens an anime's page with one of its episodes selected (a film has just its page).
    func show(_ media: ALMedia, episode: Int?) {
        guard !media.isMovie, let episode else { return show(media) }
        show(mediaId: media.id, episode: episode)
    }

    func show(mediaId: Int, episode: Int) {
        appState.showDetail(for: MediaItem(id: AnimeID.episode(mediaId, episode).string, title: "", kind: .episode,
                                           seriesId: AnimeID.media(mediaId).string))
    }

    /// Search, with one genre picked.
    func search(genre: String) {
        open(.search) {
            searchText = ""
            searchFilters = SearchFilters(genres: [genre])
        }
    }
}
