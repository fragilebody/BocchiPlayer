//
//  WatchlistView.swift
//  BocchiPlayer
//
//  The signed-in user's AniList lists, one status at a time.
//

import SwiftUI
import Combine
import KitaCore

struct WatchlistView: View {
    @ObservedObject private var navigation = BocchiNavigation.shared
    @ObservedObject private var settings = SettingsStore.shared
    @State private var lists: [ALListStatus: [ALMedia]] = AnimeCatalog.shared.cachedLists() ?? [:]
    @State private var isLoading = false
    @State private var error: String?
    @State private var auth = AniListAuth()
    @State private var seenRefresh = BocchiNavigation.shared.refreshToken
    @State private var filter = ""

    private var isGuest: Bool { _ = settings.session; return AppState.shared.isBrowsingAsGuest }

    var body: some View {
        Group {
            if isGuest {
                ContentUnavailableView {
                    Label("Sign in to AniList", systemImage: "person.crop.circle.badge.plus")
                } description: {
                    Text("Your lists and progress live on AniList. Sign in to see them here and keep them up to date as you watch.")
                } actions: {
                    Button("Sign In…") {
                        Task {
                            do { try await auth.signIn() } catch { self.error = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                QuietScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Picker("List", selection: $navigation.watchlistStatus) {
                            ForEach(ALListStatus.allCases, id: \.self) { status in
                                Text("\(status.label) \(lists[status].map { "(\($0.count))" } ?? "")").tag(status)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        let all = lists[navigation.watchlistStatus] ?? []
                        let media = Self.filtered(all, by: filter)
                        if !all.isEmpty, media.isEmpty {
                            ContentUnavailableView.search(text: filter).frame(maxWidth: .infinity, minHeight: 300)
                        } else if media.isEmpty, isLoading {
                            DelayedLoadingIndicator().controlSize(.large).frame(maxWidth: .infinity, minHeight: 300)
                        } else if media.isEmpty {
                            ContentUnavailableView("Nothing here yet", systemImage: navigation.watchlistStatus.systemImage)
                                .frame(maxWidth: .infinity, minHeight: 300)
                        } else {
                            AnimeGrid(media: media)
                        }
                    }
                    .padding(AppConstants.Layout.contentPadding)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .navigationTitle("Watchlist")
        .searchable(text: $filter, placement: .toolbar, prompt: "Filter \(navigation.watchlistStatus.label)")
        .task(id: "\(settings.session?.accountKey ?? "")-\(navigation.refreshToken)") {
            let policy: CachePolicy = navigation.refreshToken != seenRefresh ? .refresh : .fresh
            seenRefresh = navigation.refreshToken
            await load(policy: policy)
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            // The catalog patched its kept lists.
            if let kept = AnimeCatalog.shared.cachedLists() { lists = kept }
        }
        .alert("Couldn't sign in", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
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

    private func load(policy: CachePolicy) async {
        guard !isGuest else { return }
        isLoading = true
        defer { isLoading = false }
        if let fresh = try? await AnimeCatalog.shared.lists(policy: policy) { lists = fresh }
    }
}
