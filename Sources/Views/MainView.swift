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
                PageStack(path: appState.detailPath, slide: appState.pageSlide) {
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
                    // One button for every page: when each brought its own, going back swapped one for the
                    // other, and the arrow flew in from the button's corner.
                    if !appState.detailPath.isEmpty || navigation.returnTo != nil {
                        ToolbarItem(placement: .navigation) {
                            Button {
                                // Else a page opened by "Show All" or a genre tag: back to where it was opened.
                                if appState.detailPath.isEmpty { navigation.goBack() } else { appState.closeDetail() }
                            } label: {
                                Label("Back", systemImage: "chevron.backward")
                            }
                            .keyboardShortcut("[", modifiers: .command)
                            .help(appState.detailPath.isEmpty ? navigation.returnTo?.helpTitle ?? "Back" : "Back")
                        }
                    }
                }
            }
        }
    }
}
