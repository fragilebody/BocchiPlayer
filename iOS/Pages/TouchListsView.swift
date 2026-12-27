//
//  TouchListsView.swift
//  BocchiPlayer (iOS)
//
//  The user's lists, one at a time, picked in the row at the top.
//

import SwiftUI
import KitaCore

struct TouchListsView: View {
    @Bindable var navigation: TouchNavigation
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @State private var auth = AccountSignIn()
    @State private var filters = WatchlistFilters()

    var body: some View {
        Group {
            if isGuest {
                SignInPrompt(auth: auth)
            } else {
                // Each list starts at its top, without the last one's filters.
                ListPage(status: navigation.list, filters: $filters)
                    .id(navigation.list)
                    .onChange(of: navigation.list) { filters = WatchlistFilters() }
                    .scrollAwayBar {
                        VStack(spacing: 0) {
                            BarSearchField(prompt: "Filter by title", text: $filters.text)
                            ListPicker(list: $navigation.list, counts: WatchlistModel.shared.counts)
                        }
                    }
            }
        }
        .navigationTitle("Lists")
        .toolbarTitleDisplayMode(.inline)
    }
}

private struct ListPicker: View {
    @Binding var list: ALListStatus
    let counts: [ALListStatus: Int]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(ALListStatus.allCases, id: \.self) { status in
                        let isPicked = status == list
                        Button { list = status } label: {
                            HStack(spacing: 5) {
                                Text(status.label).fontWeight(isPicked ? .semibold : .regular)
                                if let count = counts[status], count > 0 {
                                    Text(count.formatted()).monospacedDigit().opacity(0.7)
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(isPicked ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .contentShape(.capsule)
                            .glassEffect(isPicked ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isPicked ? .isSelected : [])
                    }
                }
                .padding(.horizontal, TouchLayout.margin)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
            // The glass has a shadow.
            .scrollClipDisabled()
            .onChange(of: list, initial: true) { _, list in withAnimation { proxy.scrollTo(list, anchor: .center) } }
        }
    }
}

private struct ListPage: View {
    let status: ALListStatus
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.listService) private var service
    @Binding var filters: WatchlistFilters
    @State private var position = ScrollPosition()
    @State private var isShowingFilters = false
    /// One order for every list.
    @AppStorage("watchlistSort") private var sort = WatchlistSort.default
    /// `sort` where the service has it. The other account's choice stays saved until another is made.
    private var order: Binding<WatchlistSort> { Binding { sort.offered(on: service) } set: { sort = $0 } }
    private let watchlist = WatchlistModel.shared

    var body: some View {
        let all = watchlist.lists[status] ?? []
        let shown = order.wrappedValue.sorted(filters.apply(to: all), language: titleLanguage)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let chips = filters.chips
                if !chips.isEmpty {
                    FilterChipRow(chips: chips) { filters.remove($0) } onClear: { filters = WatchlistFilters() }
                        .padding(.horizontal, TouchLayout.margin)
                }
                TouchPosterGrid(media: shown)
            }
            .padding(.vertical, 8)
        }
        .overlay {
            if !shown.isEmpty {
            } else if !all.isEmpty {
                ContentUnavailableView {
                    Label("No Matches", systemImage: "line.3.horizontal.decrease")
                } description: {
                    Text("No anime in \(status.label) matches these filters.")
                } actions: {
                    Button("Clear Filters") { filters = WatchlistFilters() }
                }
            } else if watchlist.isLoading {
                DelayedLoadingIndicator()
            } else {
                ContentUnavailableView("No Anime", systemImage: status.systemImage,
                                       description: Text("Anime you set to \(status.label) shows up here."))
            }
        }
        .scrollDismissesKeyboard(.immediately)
        // What is found is shown from its start.
        .scrollPosition($position)
        .onChange(of: filters.text) { position.scrollTo(edge: .top) }
        .refreshable {
            BocchiNavigation.shared.refresh()
            await load()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Filter", systemImage: "line.3.horizontal.decrease") { isShowingFilters = true }
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort By", selection: order.key) {
                        ForEach(WatchlistSort.Key.choices(on: service)) { Text($0.label).tag($0) }
                    }
                    Picker("Order", selection: order.isAscending) {
                        Text("Ascending").tag(true)
                        Text("Descending").tag(false)
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingFilters) {
            FilterSheet { WatchlistFilterForm(filters: $filters, years: WatchlistFilters.years(in: all)) }
        }
        // The service is only asked when the kept lists are too old.
        .task { await load() }
    }

    private func load() async { await watchlist.load(refreshToken: BocchiNavigation.shared.refreshToken) }
}

/// The filters over the page they narrow down.
struct FilterSheet<Form: View>: View {
    @ViewBuilder let form: Form
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            form
                .navigationTitle("Filter")
                .toolbarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .modifier(ClosesForPlayer())
    }
}
