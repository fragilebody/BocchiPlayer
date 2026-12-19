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
    static let shared = BocchiNavigation()

    @Published var section: BocchiSection = .home {
        didSet {
            guard section != oldValue else { return }
            AppState.shared.closeDetailPages()
            returnTo = nil
        }
    }
    /// The page a "Show All" came from, for the Back button. Picking a page in the sidebar forgets it.
    @Published private(set) var returnTo: BocchiSection?

    /// Opens `section` from the current page, with a Back button that returns to it.
    func open(_ section: BocchiSection) {
        let from = self.section
        self.section = section
        if from != section { returnTo = from }
    }

    func goBack() {
        guard let returnTo else { return }
        section = returnTo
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
        AppState.shared.showDetail(for: AniListMapper.item(media, language: BocchiSettings.titleLanguage))
    }

    func show(mediaId: Int) {
        AppState.shared.showDetail(for: MediaItem(id: AnimeID.media(mediaId).string, title: "", kind: .series))
    }

    /// Search, with one genre picked.
    func search(genre: String) {
        searchText = ""
        searchFilters = SearchFilters(genres: [genre])
        open(.search)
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
                    // A page opened by "Show All": back to where it was opened. Detail pages bring their own.
                    if navigation.returnTo != nil, appState.detailPath.isEmpty {
                        ToolbarItem(placement: .navigation) {
                            Button { navigation.goBack() } label: { Label("Back", systemImage: "chevron.backward") }
                                .keyboardShortcut("[", modifiers: .command)
                                .help("Back to \(navigation.returnTo?.title ?? "")")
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
