//
//  ScheduleView.swift
//  BocchiPlayer
//
//  The airing schedule, a week at a time and grouped by day (Shiru's Schedule page): Japanese
//  airings from AniList, or English dubs from AniSchedule. Above this week's, the new episodes the
//  release watcher announced that aren't watched yet.
//

import SwiftUI
import KitaCore

struct ScheduleView: View {
    enum Mode: String, CaseIterable { case sub = "Subbed", dub = "Dubbed" }

    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var watcher = ReleaseWatcher.shared
    @ObservedObject private var navigation = BocchiNavigation.shared
    @State private var seenRefresh = BocchiNavigation.shared.refreshToken
    @AppStorage("scheduleMode") private var mode: Mode = .sub
    @AppStorage("scheduleOnListOnly") private var onListOnly = false
    @State private var weekOffset = 0
    @State private var answer = Answer(mode: .sub, slots: [])
    @State private var isLoading = false
    @State private var error: String?
    @State private var openedWithUnread = ReleaseWatcher.shared.unread > 0
    @State private var dayInView = DayInView()
    /// Counts clicks on This Week while it is shown: they scroll to today.
    @State private var todayRequests = 0
    @Environment(\.isPageCovered) private var isCovered
    @Environment(\.isBrowsingAsGuest) private var isGuest
    private let watchlist = WatchlistModel.shared

    private static var calendar: Calendar { .current }

    /// The last answer, and whether it was for subs or dubs: the other's episodes aren't shown as it.
    private struct Answer: Equatable {
        var mode: Mode
        var slots: [ScheduleSlot]
    }

    private var days: [Date] { Self.week(weekOffset) }

    /// The beginnings of a week's days. Each is looked up: where clocks change at midnight, one begins at 1:00.
    static func week(_ offset: Int, now: Date = Date(), calendar: Calendar = .current) -> [Date] {
        let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: 7 * offset + $0, to: start) }
            .map { calendar.startOfDay(for: $0) }
    }

    /// The user has no lists as a guest, so the button that asks for them is ignored.
    private var showsOnlyListed: Bool { Self.showsOnlyListed(onListOnly: onListOnly, isGuest: isGuest) }
    static func showsOnlyListed(onListOnly: Bool, isGuest: Bool) -> Bool { onListOnly && !isGuest }

    var body: some View {
        // Read once per redraw: the lists have what was watched since the schedule was fetched.
        let progress = WatchProgress(lists: watchlist.lists, history: WatchHistory.shared.snapshot)
        let days = days
        let shown = ScheduleSlot.shown(answer.mode == mode ? answer.slots : [], days: days, progress: progress, onListOnly: showsOnlyListed, showAdult: settings.showAdult)
        let byDay = Dictionary(grouping: shown) { Self.calendar.startOfDay(for: $0.date) }
        let today = days.first { Self.calendar.isDateInToday($0) }
        let releases = weekOffset == 0 ? NewEpisodesStrip.releases(watcher.recent, progress: progress) : []
        let list = "\(weekOffset)-\(showsOnlyListed)-\(mode.rawValue)"
        ScrollViewReader { proxy in
            QuietScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !releases.isEmpty { NewEpisodesStrip(releases: releases).padding(.vertical, DayList.spacing) }
                    if shown.isEmpty {
                        placeholder
                    } else {
                        // One kind of row, found by its day: a row that became another kind in place kept its old cards.
                        let listed = days.filter { byDay[$0] != nil || $0 == today }
                        ForEach(listed, id: \.self) { day in
                            DayRow(day: day, isLast: day == listed.last) {
                                if let items = byDay[day] {
                                    DayCards(items: items.sorted { $0.date < $1.date }) { slot in
                                        ScheduleCard(slot: slot, isWatched: progress.hasWatched(slot.media, episode: slot.episode),
                                                     canPlay: mode == .sub)
                                    }
                                } else {
                                    Text("No episodes today").foregroundStyle(.secondary).frame(height: 56)
                                }
                            }
                        }
                    }
                }
                .scrollTargetLayout()
                .padding([.horizontal, .bottom], AppConstants.Layout.contentPadding)
            }
            .onScrollTargetVisibilityChange(idType: Date.self, threshold: 0.05) { dayInView.scrolled(to: $0) }
            .onScrollPhaseChange { _, phase in
                if phase != .idle, phase != .animating { dayInView.userScrolls() }
            }
            // Every list starts at its top: a shorter one put in place could be scrolled past its end, showing nothing.
            .id(list)
            .pinnedBar(edge: .top) {
                DayStrip(days: days, airing: Set(byDay.keys), inView: dayInView) { day in
                    show(day, with: proxy)
                }
            }
            .onChange(of: list) {
                dayInView.reset()
                open(at: shown.isEmpty ? nil : today, hasNewEpisodes: !releases.isEmpty, with: proxy)
            }
            .onChange(of: answer) { open(at: shown.isEmpty ? nil : today, hasNewEpisodes: !releases.isEmpty, with: proxy) }
            .onChange(of: todayRequests) { if let today { show(today, with: proxy) } }
        }
        .navigationTitle("Schedule")
        .navigationSubtitle(weekTitle)
        .toolbar { if !isCovered { toolbar } }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        // By its date, not only its place: a page left open into the next week loads that one.
        .task(id: "\(days.first?.timeIntervalSince1970 ?? 0)-\(mode.rawValue)-\(navigation.refreshToken)") {
            let policy: CachePolicy = navigation.refreshToken != seenRefresh ? .refresh : .fresh
            seenRefresh = navigation.refreshToken
            await load(policy: policy)
        }
        .onAppear { watcher.markRead() }
    }

    /// This week opens at today, unless the page was opened to new episodes, which are at the top.
    private func open(at today: Date?, hasNewEpisodes: Bool, with proxy: ScrollViewProxy) {
        guard let today else { return }
        let staysAtTop = openedWithUnread && hasNewEpisodes
        openedWithUnread = false
        guard !staysAtTop else { return }
        dayInView.pick(today)
        guard today != days.first else { return }
        // The user's own week is short: it only scrolls when today is out of view.
        proxy.scrollTo(today, anchor: showsOnlyListed ? nil : .top)
    }

    private func show(_ day: Date, with proxy: ScrollViewProxy) {
        dayInView.pick(day)
        withAnimation { proxy.scrollTo(day, anchor: .top) }
    }

    @ViewBuilder
    private var placeholder: some View {
        Group {
            if isLoading {
                DelayedLoadingIndicator().controlSize(.large)
            } else if let error {
                ContentUnavailableView("Couldn't load the schedule", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ContentUnavailableView("Nothing airing", systemImage: "calendar",
                                       description: Text(showsOnlyListed ? "Nothing on your lists airs this week." : "Nothing airs this week."))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            ControlGroup {
                Button { weekOffset -= 1 } label: { Label("Previous Week", systemImage: "chevron.backward") }
                    .help("Previous Week")
                Button("This Week") {
                    if weekOffset == 0 { todayRequests += 1 } else { weekOffset = 0 }
                }
                .help("Go to Today")
                Button { weekOffset += 1 } label: { Label("Next Week", systemImage: "chevron.forward") }
                    .help("Next Week")
            }
        }
        if !isGuest {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $onListOnly) { Label("On My Lists", systemImage: "checklist").labelStyle(.titleAndIcon) }
                    .help(onListOnly ? "Showing anime on your lists" : "Show only anime on your lists")
            }
        }
        ToolbarGroupSpacer()
        ToolbarItem(placement: .primaryAction) {
            Picker("Audio", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Japanese airings with subtitles, or English dubs")
        }
    }

    private var weekTitle: String {
        let format = Date.FormatStyle().month(.abbreviated).day()
        return [days.first, days.last].compactMap { $0?.formatted(format) }.joined(separator: " – ")
    }

    /// An answer for a week no longer shown is dropped (`Task.isCancelled`).
    private func load(policy: CachePolicy) async {
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        guard let start = days.first, let end = Self.week(weekOffset + 1).first else { return }
        let mode = mode
        do {
            let loaded: [ScheduleSlot]
            switch mode {
            case .sub:
                let entries = try await AnimeCatalog.shared.schedule(from: start, to: end, policy: policy)
                loaded = entries.map { ScheduleSlot(id: "\($0.id)", media: $0.media, episode: $0.episode,
                                                    date: Date(timeIntervalSince1970: TimeInterval($0.airingAt))) }
            case .dub:
                loaded = ScheduleSlot.dubs(try await AniSchedule.shared.dubSchedule(), from: start, to: end)
            }
            guard !Task.isCancelled else { return }
            answer = Answer(mode: mode, slots: loaded)
            error = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }
}

/// An episode's place in the schedule.
struct ScheduleSlot: Identifiable, Hashable {
    var id: String
    var media: ALMedia
    var episode: Int?
    var date: Date
    var isDelayed = false

    /// "Ep 11 of 12 · 7:15 AM · Watched"
    func detail(isWatched: Bool, now: Date = Date()) -> String {
        var parts = [media.episodeLabel(episode), date.formatted(date: .omitted, time: .shortened)].compactMap { $0 }
        if isDelayed { parts.append("Delayed") } else if isWatched { parts.append("Watched") } else if date <= now { parts.append("Aired") }
        return parts.joined(separator: " · ")
    }

    /// The episode its anime's page opens at: this one, or the latest out when it hasn't aired (the
    /// page has only what is out).
    func episodeToOpen(now: Date = Date()) -> Int? {
        guard let episode, date > now, let next = media.nextAiringEpisode else { return episode }
        // The next episode may have come out since AniList was asked.
        let isOut = next.airingAt.map { TimeInterval($0) <= now.timeIntervalSince1970 } ?? false
        let latest = min(episode - 1, isOut ? next.episode : next.episode - 1)
        return latest > 0 ? latest : nil
    }

    /// Nothing left to do about it: watched, or out and not on the user's lists.
    func isDimmed(isWatched: Bool, now: Date = Date()) -> Bool {
        isWatched || (date <= now && media.mediaListEntry?.status == nil)
    }

    /// The slots of `days`, each with the list entry the user has now.
    static func shown(_ slots: [ScheduleSlot], days: [Date], progress: WatchProgress, onListOnly: Bool, showAdult: Bool,
                      calendar: Calendar = .current) -> [ScheduleSlot] {
        let days = Set(days)
        return slots.compactMap { slot in
            guard days.contains(calendar.startOfDay(for: slot.date)), showAdult || slot.media.isAdult != true else { return nil }
            var slot = slot
            slot.media.mediaListEntry = progress.entries[slot.media.id] ?? slot.media.mediaListEntry
            return onListOnly && slot.media.mediaListEntry?.status == nil ? nil : slot
        }
    }

    /// AniSchedule gives each dub's next episode and its date; dubs air weekly, so the week shown
    /// gets that date moved by whole weeks, with the episode number moved alike.
    static func dubs(_ schedule: [AniScheduleDub], from start: Date, to end: Date) -> [ScheduleSlot] {
        schedule.compactMap { dub -> ScheduleSlot? in
            guard let media = dub.media?.media, let date = dub.date, let number = dub.episodeNumber else { return nil }
            let weeks = Int((start.timeIntervalSince(date) / (7 * 86_400)).rounded(.up))
            guard let moved = Calendar.current.date(byAdding: .weekOfYear, value: weeks, to: date), moved < end else { return nil }
            let episode = number + weeks
            if episode < 1 || (dub.episodes.map { episode > $0 } ?? false) { return nil }
            if weeks > 0, dub.isDelayed { return nil }
            return ScheduleSlot(id: "dub-\(media.id)-\(episode)", media: media, episode: episode, date: moved, isDelayed: weeks == 0 && dub.isDelayed)
        }
    }
}

/// Which episodes the user has seen, by their lists and by what was played here.
struct WatchProgress {
    let entries: [Int: ALListEntry]
    let history: WatchHistory.Snapshot

    init(lists: [ALListStatus: [ALMedia]], history: WatchHistory.Snapshot) {
        entries = Dictionary(lists.values.joined().compactMap { media in media.mediaListEntry.map { (media.id, $0) } },
                             uniquingKeysWith: { a, _ in a })
        self.history = history
    }

    /// As an anime's page has it (`AniListMapper.episodes`). A film is its one episode.
    func hasWatched(_ media: ALMedia, episode: Int?) -> Bool {
        hasWatched(entry: entries[media.id] ?? media.mediaListEntry, mediaId: media.id, episode: episode ?? 1)
    }

    func hasWatched(_ release: ReleaseWatcher.Release) -> Bool {
        guard let mediaId = release.mediaId, let episode = release.episode else { return false }
        return hasWatched(entry: entries[mediaId], mediaId: mediaId, episode: episode)
    }

    private func hasWatched(entry: ALListEntry?, mediaId: Int, episode: Int) -> Bool {
        entry?.status == .completed || episode <= entry?.progress ?? 0
            || history.entry(AnimeID.episode(mediaId, episode).string)?.isPlayed == true
    }
}

/// The day the week is scrolled to. Kept apart from the page, so scrolling redraws only the strip.
@Observable
final class DayInView {
    private(set) var day: Date?
    /// Picked in the strip: near the end of the week it can't scroll all the way to the top.
    @ObservationIgnored private var isPicked = false

    func pick(_ day: Date) {
        self.day = day
        isPicked = true
    }

    func userScrolls() { isPicked = false }

    func scrolled(to days: [Date]) {
        guard !isPicked, let first = days.min(), first != day else { return }
        day = first
    }

    func reset() {
        day = nil
        isPicked = false
    }
}

/// The week's days: a click scrolls to one.
private struct DayStrip: View {
    let days: [Date]
    let airing: Set<Date>
    let inView: DayInView
    let onPick: (Date) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(days, id: \.self) { day in
                let isToday = Calendar.current.isDateInToday(day)
                let isInView = inView.day == day
                Button { onPick(day) } label: {
                    Text(day.formatted(.dateTime.weekday(.abbreviated).day()))
                        .font(.callout.weight(isInView ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background { if isInView { Capsule().fill(.quaternary) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!airing.contains(day) && !isToday)
                .accessibilityLabel(DayList.spokenDate(day))
                .accessibilityAddTraits(isInView ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

private struct ScheduleCard: View {
    let slot: ScheduleSlot
    let isWatched: Bool
    /// The sources know subbed releases by this number; a dub's may not be out where they look.
    let canPlay: Bool

    var body: some View {
        DayCard(media: slot.media, detail: slot.detail(isWatched: isWatched), status: slot.media.mediaListEntry?.status,
                isDimmed: slot.isDimmed(isWatched: isWatched)) {
            BocchiNavigation.shared.show(slot.media, episode: slot.episodeToOpen())
        } menu: {
            if canPlay, slot.date <= Date() {
                let episode = slot.episode ?? 1
                Button(slot.media.isMovie ? "Play" : "Play Episode \(episode)") {
                    BocchiRouter.shared.play(episodeId: AnimeID.episode(slot.media.id, episode).string)
                }
                Divider()
            }
            AnimeContextMenu(media: slot.media)
        }
    }
}

/// What the release watcher found lately, newest first, each one playable.
struct NewEpisodesStrip: View {
    let releases: [ReleaseWatcher.Release]

    /// The ones from the last two weeks that aren't watched yet.
    static func releases(_ recent: [ReleaseWatcher.Release], progress: WatchProgress, now: Date = Date()) -> [ReleaseWatcher.Release] {
        recent.filter { now.timeIntervalSince($0.date) < 14 * 86_400 && !progress.hasWatched($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New Episodes").font(.title3.bold())
            CardRow(cards: shown.map(card), metrics: Self.metrics,
                    onSelect: { id in if let release = shown.first(where: { "\($0.id)" == id }) { open(release) } }, menu: menu)
            // The row runs to the window's edges, its first card in line with the title.
            .padding(.horizontal, -AppConstants.Layout.contentPadding)
        }
    }

    private var shown: [ReleaseWatcher.Release] { Array(releases.prefix(20)) }

    private static let metrics = CardRowMetrics(card: CGSize(width: 256, height: 76), picture: CGRect(x: 8, y: 8, width: 40, height: 60), cornerRadius: 5,
                                                caption: CGRect(x: 58, y: 8, width: 190, height: 60), spacing: 12,
                                                sideInset: AppConstants.Layout.contentPadding, verticalInset: 0, grows: false)

    private func card(_ release: ReleaseWatcher.Release) -> RowCard {
        let when = release.date.formatted(.relative(presentation: .named)), picture = release.mediaId.flatMap {
            AnimeArtwork.request(id: $0, kind: "cover", url: release.coverURL)
        }
        return RowCard(id: "\(release.id)", picture: picture, symbol: picture == nil ? "dot.radiowaves.up.forward" : "", title: release.title,
                       caption: CardPart("release \(release.title)\n\(release.detail)\n\(when)") {
                           VStack(alignment: .leading, spacing: 3) {
                               Text(release.title).font(.subheadline.weight(.medium)).lineLimit(1)
                               Text(release.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                               Text(when).font(.caption2).foregroundStyle(.tertiary)
                           }
                           .frame(maxHeight: .infinity)
                       },
                       backdrop: CardPart("release") {
                           RoundedRectangle(cornerRadius: AppConstants.Layout.cardCornerRadius).fill(.quaternary.opacity(0.4))
                       },
                       tips: [CardTip(release.magnet != nil || release.episodeId != nil ? "Play" : "Show", in: CGRect(x: 0, y: 0, width: 256, height: 76))],
                       label: "\(release.title), \(release.detail), \(when)")
    }

    private func menu(_ id: String) -> NSMenu? {
        guard let release = shown.first(where: { "\($0.id)" == id }) else { return nil }
        let menu = NSMenu()
        if let mediaId = release.mediaId { menu.addItem(ClosureMenuItem("Show Anime") { show(release, mediaId: mediaId) }) }
        if let magnet = release.magnet {
            menu.addItem(ClosureMenuItem("Copy Magnet Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(magnet, forType: .string)
            })
        }
        return menu.items.isEmpty ? nil : menu
    }

    private func open(_ release: ReleaseWatcher.Release) {
        if let magnet = release.magnet { BocchiRouter.shared.play(magnet: magnet) }
        else if let episodeId = release.episodeId { BocchiRouter.shared.play(episodeId: episodeId) }
        else if let mediaId = release.mediaId { show(release, mediaId: mediaId) }
    }

    private func show(_ release: ReleaseWatcher.Release, mediaId: Int) {
        if let episode = release.episode { BocchiNavigation.shared.show(mediaId: mediaId, episode: episode) }
        else { BocchiNavigation.shared.show(mediaId: mediaId) }
    }
}
