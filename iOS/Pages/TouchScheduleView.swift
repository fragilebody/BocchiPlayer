//
//  TouchScheduleView.swift
//  BocchiPlayer (iOS)
//
//  What airs in a week, day by day. The row of days at the top jumps to one, as on the Mac.
//

import SwiftUI
import KitaCore

@Observable
final class TouchScheduleModel {
    /// The last answer, and what it is for: another week's or audio's episodes aren't shown as it.
    struct Answer: Equatable {
        var week: Date?
        var mode = Schedule.Mode.sub
        var slots: [ScheduleSlot] = []

        /// Changes when there is something to show for other days, or for the first time.
        struct Opening: Equatable { var week: Date?; var mode: Schedule.Mode; var isEmpty: Bool }
        var opening: Opening { Opening(week: week, mode: mode, isEmpty: slots.isEmpty) }
    }

    private(set) var answer = Answer()
    private(set) var isLoading = false
    private(set) var error: String?

    func load(week: Int, mode: Schedule.Mode, policy: CachePolicy = .fresh) async {
        guard let start = Schedule.week(week).first, let end = Schedule.week(week + 1).first else { return }
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            let slots = try await Schedule.slots(mode, from: start, to: end, policy: policy)
            // One for a week no longer shown is dropped.
            guard !Task.isCancelled else { return }
            answer = Answer(week: start, mode: mode, slots: slots)
            error = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }
}

struct TouchScheduleView: View {
    @ObservedObject private var settings = BocchiSettings.shared
    @AppStorage("scheduleMode") private var mode: Schedule.Mode = .sub
    @AppStorage("scheduleOnListOnly") private var onListOnly = false
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @State private var model = TouchScheduleModel()
    @State private var week = 0
    @State private var dayInView = DayInView()
    /// Counts taps on Today while its week is shown: they scroll to it.
    @State private var todayRequests = 0
    private let watchlist = WatchlistModel.shared

    var body: some View {
        // Read once per redraw: the lists have what was watched since the schedule was fetched.
        let progress = WatchProgress(lists: watchlist.lists, history: WatchHistory.shared.snapshot)
        let days = Schedule.week(week)
        let onlyListed = Schedule.showsOnlyListed(onListOnly: onListOnly, isGuest: isGuest)
        let slots = model.answer.week == days.first && model.answer.mode == mode ? model.answer.slots : []
        let shown = ScheduleSlot.shown(slots, days: days, progress: progress, onListOnly: onlyListed, showAdult: settings.showAdult)
        let byDay = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.date) }
        let today = days.first { Calendar.current.isDateInToday($0) }
        let listed = days.filter { byDay[$0] != nil || $0 == today }
        let list = "\(week)-\(onlyListed)-\(mode.rawValue)"
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !shown.isEmpty {
                        ForEach(listed, id: \.self) { day in
                            DayRow(day: day, isLast: day == listed.last) {
                                if let items = byDay[day] {
                                    TouchDayCards(items: items.sorted { $0.date < $1.date }) { slot in
                                        SlotCard(slot: slot, isWatched: progress.hasWatched(slot.media, episode: slot.episode), canPlay: mode == .sub)
                                    }
                                } else {
                                    Text("No episodes today").foregroundStyle(.secondary).frame(minHeight: 56)
                                }
                            }
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.leading, TouchLayout.margin - 8)
                .padding(.trailing, TouchLayout.margin)
                .padding(.bottom, 24)
            }
            .overlay { if shown.isEmpty { ScheduleNote(isLoading: model.isLoading, error: model.error, onlyListed: onlyListed) } }
            .onScrollTargetVisibilityChange(idType: Date.self, threshold: 0.05) { dayInView.scrolled(to: $0) }
            .onScrollPhaseChange { _, phase in
                if phase != .idle, phase != .animating { dayInView.userScrolls() }
            }
            .refreshable { await model.load(week: week, mode: mode, policy: .refresh) }
            // Every list starts at its top.
            .id(list)
            .safeAreaBar(edge: .top) {
                DayStrip(days: days, airing: Set(byDay.keys), inView: dayInView, onWeek: { week += $0 }) { show($0, with: proxy) }
            }
            .onChange(of: list) {
                dayInView.reset()
                open(at: shown.isEmpty ? nil : today, isFirst: today == days.first, with: proxy)
            }
            // Not for another answer about the same days: the user may have scrolled on.
            .onChange(of: model.answer.opening) { open(at: shown.isEmpty ? nil : today, isFirst: today == days.first, with: proxy) }
            .onChange(of: todayRequests) { if let today { show(today, with: proxy) } }
        }
        .navigationTitle("Schedule")
        .navigationSubtitle(weekTitle(days))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Today") { if week == 0 { todayRequests += 1 } else { week = 0 } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Show", systemImage: "line.3.horizontal.decrease") {
                    if !isGuest { Toggle("Only My Lists", systemImage: "bookmark", isOn: $onListOnly) }
                    Picker("Audio", selection: $mode) {
                        ForEach(Schedule.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
            }
        }
        // By its date, not only its place: a page left open into the next week loads that one.
        .task(id: "\(days.first?.timeIntervalSince1970 ?? 0)-\(mode.rawValue)") { await model.load(week: week, mode: mode) }
    }

    /// This week opens at today.
    private func open(at today: Date?, isFirst: Bool, with proxy: ScrollViewProxy) {
        guard let today else { return }
        dayInView.pick(today)
        if !isFirst { proxy.scrollTo(today, anchor: .top) }
    }

    private func show(_ day: Date, with proxy: ScrollViewProxy) {
        dayInView.pick(day)
        withAnimation { proxy.scrollTo(day, anchor: .top) }
    }

    private func weekTitle(_ days: [Date]) -> String {
        [days.first, days.last].compactMap { $0?.formatted(.dateTime.month(.abbreviated).day()) }.joined(separator: " – ")
    }
}

private struct ScheduleNote: View {
    let isLoading: Bool
    let error: String?
    let onlyListed: Bool

    var body: some View {
        if isLoading {
            DelayedLoadingIndicator()
        } else if let error {
            ContentUnavailableView("Couldn't load the schedule", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ContentUnavailableView("Nothing airing", systemImage: "calendar",
                                   description: Text(onlyListed ? "Nothing on your lists airs this week." : "Nothing airs this week."))
        }
    }
}

/// The week's days between the arrows to the weeks around it.
private struct DayStrip: View {
    let days: [Date]
    let airing: Set<Date>
    let inView: DayInView
    let onWeek: (Int) -> Void
    let onPick: (Date) -> Void

    var body: some View {
        HStack(spacing: 0) {
            arrow("chevron.backward", "Previous Week", -1)
            ForEach(days, id: \.self) { day in
                let isToday = Calendar.current.isDateInToday(day)
                let isInView = inView.day == day
                let isEmpty = !airing.contains(day) && !isToday
                Button { onPick(day) } label: {
                    VStack(spacing: 3) {
                        Text(day.formatted(.dateTime.weekday(.narrow))).font(.caption2).foregroundStyle(.secondary)
                        Text(day.formatted(.dateTime.day()))
                            .font(.callout.weight(isInView ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isInView ? AnyShapeStyle(.white) : isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .frame(width: 32, height: 32)
                            .background { if isInView { Circle().fill(.tint) } }
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(.rect)
                    .opacity(isEmpty ? 0.35 : 1)
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
                .accessibilityLabel(DayList.spokenDate(day))
                .accessibilityAddTraits(isInView ? .isSelected : [])
            }
            arrow("chevron.forward", "Next Week", 1)
        }
        // The row has room for seven days, not for larger letters.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    private func arrow(_ symbol: String, _ label: String, _ step: Int) -> some View {
        Button { onWeek(step) } label: {
            Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 36, height: 50)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct SlotCard: View {
    let slot: ScheduleSlot
    let isWatched: Bool
    /// The sources know subbed releases by this number; a dub's may not be out where they look.
    let canPlay: Bool

    var body: some View {
        TouchDayCard(media: slot.media, detail: slot.detail(isWatched: isWatched), status: slot.media.mediaListEntry?.status,
                     isDimmed: slot.isDimmed(isWatched: isWatched)) {
            BocchiNavigation.shared.show(slot.media, episode: slot.episodeToOpen())
        } menu: {
            if canPlay, slot.date <= Date() {
                let episode = slot.episode ?? 1
                Button(slot.media.isMovie ? "Play" : "Play Episode \(episode)", systemImage: "play") {
                    BocchiRouter.shared.play(episodeId: AnimeID.episode(slot.media.id, episode).string)
                }
            }
            AnimeListMenu(media: slot.media)
        }
    }
}
