//
//  MainView.swift
//  BocchiPlayer
//
//  The library: a sidebar of pages, with anime pages sliding in over them (KitaCore's `PageStack`,
//  as in KitaPlayer). The open pages live in `AppState`, so they are still there after the player.
//

import SwiftUI
import KitaCore

struct MainView: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var navigation = BocchiNavigation.shared

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: AppConstants.Layout.sidebarMinWidth, ideal: AppConstants.Layout.sidebarIdealWidth,
                                                max: AppConstants.Layout.sidebarMaxWidth)
        } detail: {
            NavigationStack {
                PageStack(path: appState.detailPath) {
                    switch navigation.section {
                    case .home: AnimeHomeView()
                    case .search: AnimeSearchView()
                    case .schedule: ScheduleView()
                    case .history: HistoryView()
                    case .watchlist(let status): WatchlistView(status: status)
                    case .torrents: TorrentsView()
                    case .library: LibraryView()
                    }
                } page: { route in
                    if let mediaId = LibraryRoute.mediaId(route.itemId) {
                        LibraryFilesView(mediaId: mediaId)
                    } else {
                        AnimeDetailView(route: route)
                    }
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
}
