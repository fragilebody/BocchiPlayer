//
//  WatchlistView.swift
//  BocchiPlayer
//
//  One of the signed-in user's AniList lists, picked in the sidebar.
//

import SwiftUI
import KitaCore

struct WatchlistView: View {
    let status: ALListStatus
    @ObservedObject private var navigation = BocchiNavigation.shared
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @State private var auth = AniListAuth()
    @State private var filter = ""
    @FocusState private var isFilterFocused: Bool
    private let watchlist = WatchlistModel.shared

    var body: some View {
        if isGuest {
            signInPrompt
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
                .navigationTitle("Watchlist")
        } else {
            list
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
                .navigationTitle(status.label)
                .navigationSubtitle(subtitle)
                .searchable(text: $filter, placement: .toolbar, prompt: "Filter")
                .searchFocused($isFilterFocused)
                .takesFindFocus($isFilterFocused)
                .onChange(of: status) { filter = "" }
        }
    }

    private var subtitle: String {
        guard let count = watchlist.counts[status], count > 0 else { return "" }
        return "\(count.formatted()) anime"
    }

    private var list: some View {
        QuietScrollView {
            Group {
                let all = watchlist.lists[status] ?? []
                let media = Self.filtered(all, by: filter)
                if !media.isEmpty {
                    AnimeGrid(media: media)
                } else if !all.isEmpty {
                    ContentUnavailableView.search(text: filter).frame(maxWidth: .infinity, minHeight: 400)
                } else if watchlist.isLoading {
                    DelayedLoadingIndicator().controlSize(.large).frame(maxWidth: .infinity, minHeight: 400)
                } else {
                    ContentUnavailableView("No Anime", systemImage: status.systemImage,
                                           description: Text("Anime you set to \(status.label) shows up here."))
                        .frame(maxWidth: .infinity, minHeight: 400)
                }
            }
            .padding(AppConstants.Layout.contentPadding)
        }
        // Each list starts at its top.
        .id(status)
    }

    private var signInPrompt: some View {
        ContentUnavailableView {
            Label("Sign In to AniList", systemImage: "person.crop.circle.badge.plus")
        } description: {
            Text("Your lists and progress live on AniList. Sign in to see them here and keep them up to date as you watch.")
        } actions: {
            Button("Sign In…") { Task { await auth.signInReportingErrors() } }
                .buttonStyle(.borderedProminent)
        }
    }

    /// The entries whose title, in any language or any synonym, contains every word typed.
    static func filtered(_ media: [ALMedia], by text: String) -> [ALMedia] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return media }
        return media.filter { m in
            let titles = ([m.title.romaji, m.title.english, m.title.native] + (m.synonyms ?? [])).compactMap { $0 }
            return words.allSatisfy { word in titles.contains { $0.localizedStandardContains(word) } }
        }
    }
}

extension View {
    /// Edit ▸ Find… puts the cursor in this page's search field, also when it opened the page.
    func takesFindFocus(_ isFocused: FocusState<Bool>.Binding) -> some View {
        modifier(FindFocus(isFocused: isFocused))
    }
}

private struct FindFocus: ViewModifier {
    @ObservedObject private var navigation = BocchiNavigation.shared
    let isFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        content.task(id: navigation.wantsSearchFocus) {
            guard navigation.wantsSearchFocus else { return }
            // A page Find has just opened puts its field in the toolbar a moment later, and focus
            // asked for before that is dropped.
            for _ in 0..<10 {
                isFocused.wrappedValue = true
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { break }
                if isFocused.wrappedValue { break }
            }
            navigation.wantsSearchFocus = false
        }
    }
}
