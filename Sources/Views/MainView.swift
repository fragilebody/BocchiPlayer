//
//  MainView.swift
//  BocchiPlayer
//
//  The library: a sidebar of pages, with anime pages sliding in over them (KitaCore's `PageStack`,
//  as in KitaPlayer). The open pages live in `AppState`, so they are still there after the player.
//

import SwiftUI
import Combine
import KitaCore

enum BocchiSection: Hashable, Identifiable {
    case home, search, schedule, watchlist, torrents, library

    var id: Self { self }

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .schedule: return "Schedule"
        case .watchlist: return "Watchlist"
        case .torrents: return "Torrents"
        case .library: return "Library"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .schedule: return "calendar"
        case .watchlist: return "list.bullet.rectangle"
        case .torrents: return "arrow.up.arrow.down.circle"
        case .library: return "internaldrive"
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
        var watchlistStatus: ALListStatus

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
            .sink { [weak self] _ in self?.returnStack.removeAll() }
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
            searchFilters: searchFilters,
            watchlistStatus: watchlistStatus
        )
        let shouldRemember = self.section != section || !current.detailPath.isEmpty
        configure()
        isNavigatingProgrammatically = true
        self.section = section
        isNavigatingProgrammatically = false
        appState.closeDetailPages()
        if shouldRemember { returnStack.append(current) }
    }

    func goBack() {
        guard let target = returnStack.popLast() else { return }
        isNavigatingProgrammatically = true
        section = target.section
        isNavigatingProgrammatically = false
        searchText = target.searchText
        searchFilters = target.searchFilters
        watchlistStatus = target.watchlistStatus
        appState.restoreDetailPages(target.detailPath, selection: target.detailSelection, animated: false)
    }
    /// What Search was last asked for, so the page comes back the same.
    @Published var searchText = ""
    @Published var searchFilters = SearchFilters()
    @Published var watchlistStatus: ALListStatus = .current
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

    /// Search, with one genre picked.
    func search(genre: String) {
        open(.search) {
            searchText = ""
            searchFilters = SearchFilters(genres: [genre])
        }
    }
}

struct MainView: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var navigation = BocchiNavigation.shared
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var reachability = ServerReachability.shared
    @ObservedObject private var watcher = ReleaseWatcher.shared
    @Environment(\.openSettings) private var openSettings
    /// The sidebar's own copy of the section, for the same reason as KitaPlayer's.
    @State private var sidebarSelection: BocchiSection = BocchiNavigation.shared.section

    private var isGuest: Bool { _ = settings.session; return AppState.shared.isBrowsingAsGuest }

    var body: some View {
        NavigationSplitView {
            List(selection: $sidebarSelection) {
                Section("Browse") {
                    sidebarLink(.home)
                    sidebarLink(.search)
                    sidebarLink(.schedule)
                    sidebarLink(.watchlist)
                }
                Section("Torrents") {
                    sidebarLink(.torrents)
                    sidebarLink(.library)
                }
            }
            .listStyle(.sidebar)
            .onChange(of: sidebarSelection) { _, section in
                if navigation.section != section { navigation.section = section }
            }
            .onChange(of: navigation.section) { _, section in
                if sidebarSelection != section { sidebarSelection = section }
            }
            .navigationSplitViewColumnWidth(min: AppConstants.Layout.sidebarMinWidth, ideal: AppConstants.Layout.sidebarIdealWidth,
                                            max: AppConstants.Layout.sidebarMaxWidth)
            .safeAreaInset(edge: .bottom) { accountFooter }
        } detail: {
            NavigationStack {
                PageStack(path: appState.detailPath) {
                    switch navigation.section {
                    case .home: AnimeHomeView()
                    case .search: AnimeSearchView()
                    case .schedule: ScheduleView()
                    case .watchlist: WatchlistView()
                    case .torrents: TorrentsView()
                    case .library: TorrentLibraryView()
                    }
                } page: { route in
                    AnimeDetailView(route: route)
                }
                .toolbar {
                    // A page opened by "Show All" or a detail genre tag: back to where it was opened.
                    // Detail pages bring their own.
                    if let returnTo = navigation.returnTo, appState.detailPath.isEmpty {
                        ToolbarItem(placement: .navigation) {
                            Button { navigation.goBack() } label: { Label("Back", systemImage: "chevron.backward") }
                                .keyboardShortcut("[", modifiers: .command)
                                .help(returnTo.helpTitle)
                        }
                    }
                }
            }
        }
    }

    private func sidebarLink(_ section: BocchiSection) -> some View {
        NavigationLink(value: section) {
            Label(section.title, systemImage: section.systemImage)
        }
        .badge(section == .schedule ? watcher.unread : 0)
        // The list's selection doesn't see through this function to the link's value (as in KitaPlayer).
        .tag(section)
    }

    private var accountFooter: some View {
        VStack(spacing: 0) {
            if reachability.isOffline {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash").foregroundStyle(.orange)
                    Text("Offline").font(.subheadline).fontWeight(.medium)
                    Spacer()
                    Button("Retry") { reachability.check() }.controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
            HStack(spacing: 10) {
                avatar
                VStack(alignment: .leading, spacing: 2) {
                    Text(isGuest ? "Guest" : settings.session?.userName ?? "AniList")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Text(isGuest ? "Not signed in to AniList" : "AniList")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button { openSettings() } label: {
                    Image(systemName: "gearshape").font(.title3)
                }
                .buttonStyle(.borderless)
                .help("Settings")
            }
            .padding(12)
        }
        .background(.regularMaterial)
    }

    private var avatar: some View {
        let size = AppConstants.Layout.sidebarAvatarSize
        return CachedImage(isGuest ? nil : Artwork.avatarRequest(width: size)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.tint)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
