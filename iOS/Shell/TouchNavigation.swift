//
//  TouchNavigation.swift
//  BocchiPlayer (iOS)
//
//  Where the app is: the tab, and the pages opened in each. The shared code opens anime through
//  `AppState.detailPath`, which knows of one stack only, so that follows the tab on screen and what is added
//  to it there is opened here.
//

import Combine
import Foundation
import KitaCore

enum TouchTab: Hashable, CaseIterable {
    case home, schedule, lists, library, search
}

/// A page opened over a tab's first.
enum TouchPage: Hashable {
    case anime(DetailRoute)
    /// Every episode of an anime, one below the other.
    case episodes(DetailRoute)
    /// AniList's answer to a search: a row's "Show All", or a genre.
    case browse(title: String, SearchFilters)

    var route: DetailRoute? {
        if case .anime(let route) = self { return route }
        return nil
    }
}

@MainActor
@Observable
final class TouchNavigation {
    static let shared = TouchNavigation()

    var tab: TouchTab = .home {
        didSet {
            guard tab != oldValue else { return }
            selections[oldValue] = appState.detailSelection
            tellAppState()
        }
    }
    private var paths: [TouchTab: [TouchPage]] = [:]
    /// The list the Lists tab shows.
    var list: ALListStatus = .current
    /// What the Library tab shows.
    var library: TouchLibraryPart = .files
    var isShowingSettings = false
    /// The anime the user is asked about before it leaves their list.
    var removing: ALMedia?
    /// The files the user is asked about before they are deleted.
    var deleting: LibraryActions.TrashQuestion?

    /// The episodes picked on the pages of the tabs not on screen.
    @ObservationIgnored private var selections: [TouchTab: [DetailRoute: String]] = [:]
    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()

    init(appState: AppState? = nil, navigation: BocchiNavigation? = nil) {
        self.appState = appState ?? .shared
        // Both tell before they change.
        self.appState.$detailPath
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.follow() }
            .store(in: &subscriptions)
        (navigation ?? .shared).$section
            .dropFirst()
            .sink { [weak self] in self?.go(to: $0) }
            .store(in: &subscriptions)
    }

    subscript(path tab: TouchTab) -> [TouchPage] {
        get { paths[tab] ?? [] }
        set {
            guard newValue != paths[tab] ?? [] else { return }
            paths[tab] = newValue
            if tab == self.tab { tellAppState() }
        }
    }

    func open(_ page: TouchPage) { self[path: tab].append(page) }

    /// A tab, as the shared code names it.
    private func go(to section: BocchiSection) {
        switch section {
        case .home: tab = .home
        case .search: tab = .search
        case .schedule: tab = .schedule
        case .history, .torrents, .library:
            library = section == .history ? .history : section == .torrents ? .torrents : .files
            tab = .library
        case .watchlist(let status):
            list = status
            tab = .lists
        }
    }

    private var routes: [DetailRoute] { self[path: tab].compactMap(\.route) }

    private func tellAppState() {
        guard appState.detailPath != routes else { return }
        let kept = (selections[tab] ?? [:]).merging(appState.detailSelection) { $1 }
        appState.restoreDetailPages(routes, selection: kept)
    }

    /// The shared code opened an anime, or closed them all.
    private func follow() {
        let theirs = appState.detailPath, ours = routes
        guard theirs != ours else { return }
        if theirs.starts(with: ours) {
            paths[tab, default: []] += theirs.dropFirst(ours.count).map(TouchPage.anime)
        } else if theirs.isEmpty {
            paths[tab] = []
        }
    }
}
