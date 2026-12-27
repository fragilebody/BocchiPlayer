//
//  TouchTabs.swift
//  BocchiPlayer (iOS)
//
//  The five tabs, each with its own stack of pages. On an iPad they can be a sidebar.
//

import Combine
import SwiftUI
import KitaCore

struct TouchTabs: View {
    @Bindable var navigation: TouchNavigation

    var body: some View {
        TabView(selection: $navigation.tab) {
            Tab("Home", systemImage: "house", value: TouchTab.home) {
                TouchStack(tab: .home) { TouchHomeView() }
            }
            Tab("Schedule", systemImage: "calendar", value: TouchTab.schedule) {
                TouchStack(tab: .schedule) { TouchScheduleView() }
            }
            Tab("Lists", systemImage: "bookmark", value: TouchTab.lists) {
                TouchStack(tab: .lists) { TouchListsView(navigation: navigation) }
            }
            Tab("Library", systemImage: "square.stack", value: TouchTab.library) {
                TouchStack(tab: .library) { TouchLibraryView(navigation: navigation) }
            }
            Tab(value: TouchTab.search, role: .search) {
                TouchStack(tab: .search) { TouchSearchView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.never)
        .modifier(DownloadAccessory())
        .modifier(CurrentLists())
        .sheet(isPresented: $navigation.isShowingSettings) { AccountSheet() }
        .alert("Remove from List?", item: $navigation.removing) { media in
            Button("Remove", role: .destructive) { ListActions.remove(media) }
            Button("Cancel", role: .cancel) {}
        } message: { media in
            let question = ListActions.removalQuestion(media)
            Text("\(question.title)\n\(question.message)")
        }
        .alert(navigation.deleting?.title ?? "", item: $navigation.deleting) { question in
            Button("Delete", role: .destructive) { LibraryActions.trash(question) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }
}

/// Keeps the user's lists as their service has them, for the pages that show or use them.
private struct CurrentLists: ViewModifier {
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.isBrowsingAsGuest) private var isGuest
    private let watchlist = WatchlistModel.shared

    func body(content: Content) -> some View {
        content
            .task(id: "\(settings.session?.accountKey ?? "")-\(isGuest)") {
                await watchlist.load(refreshToken: BocchiNavigation.shared.refreshToken)
            }
            .onReceive(NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
                watchlist.applyKept()
            }
    }
}

/// A tab's pages.
private struct TouchStack<First: View>: View {
    let tab: TouchTab
    @ViewBuilder let first: First
    @State private var navigation = TouchNavigation.shared

    var body: some View {
        NavigationStack(path: $navigation[path: tab]) {
            first
                .navigationDestination(for: TouchPage.self) { page in
                    switch page {
                    case .anime(let route):
                        // An anime's files are among the shared code's detail pages.
                        if let mediaId = LibraryRoute.mediaId(route.itemId) { TouchFilesView(mediaId: mediaId) } else { TouchAnimeView(route: route) }
                    case .episodes(let route): TouchEpisodesView(route: route)
                    case .browse(let title, let filters): TouchBrowseView(title: title, filters: filters)
                    }
                }
        }
    }
}

