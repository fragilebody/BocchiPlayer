//
//  WatchlistView.swift
//  BocchiPlayer
//
//  One of the signed-in user's lists, picked in the sidebar.
//

import SwiftUI
import KitaCore

struct WatchlistView: View {
    let status: ALListStatus
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.isPageCovered) private var isCovered
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.listService) private var service
    @State private var auth = AccountSignIn()
    @State private var filters = WatchlistFilters()
    @State private var isShowingFilters = false
    /// One order for every list.
    @AppStorage("watchlistSort") private var sort = WatchlistSort.default
    /// `sort` where the service has it. The other account's choice stays saved until another is made.
    private var order: Binding<WatchlistSort> { Binding { sort.offered(on: service) } set: { sort = $0 } }
    private let watchlist = WatchlistModel.shared

    var body: some View {
        if isGuest {
            signInPrompt
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
                .navigationTitle("Watchlist")
        } else {
            let all = watchlist.lists[status] ?? []
            let shown = order.wrappedValue.sorted(filters.apply(to: all), language: titleLanguage)
            page(all: all, shown: shown)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
                .navigationTitle(status.label)
                .navigationSubtitle(subtitle(all: all.count, shown: shown.count))
                .pageSearch(text: $filters.text, prompt: "Filter by title")
                .toolbar { if !isCovered { toolbar(years: WatchlistFilters.years(in: all)) } }
                .onChange(of: status) { filters = WatchlistFilters() }
                // The service is only asked when the kept lists are too old.
                .task(id: status) { await watchlist.load(refreshToken: BocchiNavigation.shared.refreshToken) }
        }
    }

    private func subtitle(all: Int, shown: Int) -> String {
        guard all > 0 else { return "" }
        return filters.isEmpty ? "\(all.formatted()) anime" : "\(shown.formatted()) of \(all.formatted()) anime"
    }

    private func page(all: [ALMedia], shown: [ALMedia]) -> some View {
        QuietScrollView {
            VStack(alignment: .leading, spacing: 20) {
                let chips = filters.chips
                if !chips.isEmpty {
                    FilterChipRow(chips: chips) { filters.remove($0) } onClear: { clearFilters() }
                }
                if !shown.isEmpty {
                    AnimeGrid(media: shown)
                } else if !all.isEmpty {
                    ContentUnavailableView {
                        Label("No Matches", systemImage: "line.3.horizontal.decrease")
                    } description: {
                        Text("No anime in \(status.label) matches these filters.")
                    } actions: {
                        Button("Clear Filters") { clearFilters() }
                    }
                    .frame(maxWidth: .infinity, minHeight: 400)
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

    /// The chips' filters and the title typed.
    private func clearFilters() { filters = WatchlistFilters() }

    @ToolbarContentBuilder
    private func toolbar(years: [Int]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { isShowingFilters.toggle() } label: { Label("Filter", systemImage: "line.3.horizontal.decrease") }
                .help("Filter")
                .popover(isPresented: $isShowingFilters, arrowEdge: .bottom) {
                    WatchlistFilterForm(filters: $filters, years: years)
                }
            Menu {
                Picker("Sort By", selection: order.key) {
                    ForEach(WatchlistSort.Key.choices(on: service)) { Text($0.label).tag($0) }
                }
                Picker("Order", selection: order.isAscending) {
                    Text("Ascending").tag(true)
                    Text("Descending").tag(false)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .pickerStyle(.inline)
            .help("Sort")
        }
    }

    private var signInPrompt: some View {
        SignInPrompt(auth: auth)
    }
}

extension View {
    /// A search field in the toolbar while this page is on top. Edit ▸ Find… puts the cursor in it,
    /// also when that opened the page.
    func pageSearch(text: Binding<String>, prompt: LocalizedStringKey) -> some View {
        modifier(PageSearch(text: text, prompt: prompt))
    }
}

private struct PageSearch: ViewModifier {
    @Binding var text: String
    let prompt: LocalizedStringKey
    @Environment(\.isPageCovered) private var isCovered
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        // The field hangs off a view of its own, as in KitaPlayer: taking it off the page while an
        // anime is open over it would rebuild the page, and lose its place.
        content.background {
            if !isCovered {
                Color.clear
                    .searchable(text: $text, placement: .toolbar, prompt: prompt)
                    .searchFocused($isFocused)
                    .modifier(FindFocus(isFocused: $isFocused))
            }
        }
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
