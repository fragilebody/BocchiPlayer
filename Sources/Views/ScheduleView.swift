//
//  ScheduleView.swift
//  BocchiPlayer
//
//  The airing schedule, a week at a time and grouped by day (Shiru's Schedule page): Japanese
//  airings from AniList, or English dubs from AniSchedule. Above it, the new episodes the release
//  watcher announced.
//

import SwiftUI
import KitaCore

struct ScheduleView: View {
    enum Mode: String, CaseIterable { case sub = "Subbed", dub = "Dubbed" }

    struct Slot: Identifiable, Hashable {
        var id: String
        var media: ALMedia
        var episode: Int?
        var date: Date
        var isDelayed = false
    }

    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var watcher = ReleaseWatcher.shared
    @ObservedObject private var navigation = BocchiNavigation.shared
    @State private var seenRefresh = BocchiNavigation.shared.refreshToken
    @AppStorage("scheduleMode") private var mode: Mode = .sub
    @AppStorage("scheduleOnListOnly") private var onListOnly = false
    @State private var weekOffset = 0
    @State private var slots: [Slot] = []
    @State private var isLoading = false
    @State private var error: String?
    @State private var openedWithUnread = ReleaseWatcher.shared.unread > 0
    @Environment(\.isPageCovered) private var isCovered

    private static var calendar: Calendar { .current }

    private var weekStart: Date {
        let start = Self.calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Calendar.current.startOfDay(for: Date())
        return Self.calendar.date(byAdding: .weekOfYear, value: weekOffset, to: start) ?? start
    }

    private var days: [Date] {
        (0..<7).compactMap { Self.calendar.date(byAdding: .day, value: $0, to: weekStart) }
    }

    /// The slots to show. Built once per redraw (`body` reads it into a constant).
    private var shown: [Slot] {
        // The user's lists, read once: asking the catalog for each slot's entry looked on disk for
        // every anime never opened.
        let listed: Set<Int> = onListOnly ? Set((AnimeCatalog.shared.cachedLists() ?? [:]).values.joined().map(\.id)) : []
        return slots.filter { slot in
            (settings.showAdult || slot.media.isAdult != true)
                && (!onListOnly || slot.media.mediaListEntry?.status != nil || listed.contains(slot.media.id))
        }
    }

    var body: some View {
        let shown = shown
        let byDay = Dictionary(grouping: shown) { Self.calendar.startOfDay(for: $0.date) }
        ScrollViewReader { proxy in
        QuietScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !watcher.recent.isEmpty { NewEpisodesStrip(releases: watcher.recent) }
                if shown.isEmpty, isLoading {
                    DelayedLoadingIndicator().controlSize(.large).frame(maxWidth: .infinity, minHeight: 300)
                } else if let error, slots.isEmpty {
                    ContentUnavailableView("Couldn't load the schedule", systemImage: "exclamationmark.triangle", description: Text(error))
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    ForEach(days, id: \.self) { day in
                        if let items = byDay[Self.calendar.startOfDay(for: day)] {
                            DaySection(day: day, slots: items.sorted { $0.date < $1.date }).id(day)
                        }
                    }
                    if shown.isEmpty {
                        ContentUnavailableView("Nothing airing", systemImage: "calendar",
                                               description: Text(onListOnly ? "Nothing on your lists airs this week." : "Nothing airs this week."))
                            .frame(maxWidth: .infinity, minHeight: 300)
                    }
                }
            }
            .padding(AppConstants.Layout.contentPadding)
        }
        .onChange(of: slots) {
            // This week opens at today, unless there are new episodes to see at the top.
            guard weekOffset == 0, !openedWithUnread, let today = days.first(where: { Self.calendar.isDateInToday($0) }),
                  shown.contains(where: { Self.calendar.isDate($0.date, inSameDayAs: today) }),
                  !Self.calendar.isDate(today, inSameDayAs: weekStart) else { return }
            proxy.scrollTo(today, anchor: .top)
        }
        }
        .navigationTitle("Schedule")
        .navigationSubtitle(weekTitle)
        .toolbar { if !isCovered { toolbar } }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .task(id: "\(weekOffset)-\(mode.rawValue)-\(navigation.refreshToken)") {
            let policy: CachePolicy = navigation.refreshToken != seenRefresh ? .refresh : .fresh
            seenRefresh = navigation.refreshToken
            await load(policy: policy)
        }
        .onAppear { watcher.markRead() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { weekOffset -= 1 } label: { Label("Previous Week", systemImage: "chevron.backward") }
                .help("Previous Week")
            Button("This Week") { weekOffset = 0 }
                .disabled(weekOffset == 0)
            Button { weekOffset += 1 } label: { Label("Next Week", systemImage: "chevron.forward") }
                .help("Next Week")
        }
        ToolbarGroupSpacer()
        ToolbarItem(placement: .primaryAction) {
            Picker("Audio", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Japanese airings with subtitles, or English dubs")
        }
        ToolbarGroupSpacer()
        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: $onListOnly) { Label("On My Lists", systemImage: "checklist") }
                .help(onListOnly ? "Showing anime on your lists" : "Show only anime on your lists")
        }
    }

    private var weekTitle: String {
        let end = Self.calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let format = Date.FormatStyle().month(.abbreviated).day()
        return "\(weekStart.formatted(format)) – \(end.formatted(format))"
    }

    private func load(policy: CachePolicy) async {
        isLoading = true
        defer { isLoading = false }
        let start = weekStart
        let end = Self.calendar.date(byAdding: .day, value: 7, to: start) ?? start
        do {
            switch mode {
            case .sub:
                let entries = try await AnimeCatalog.shared.schedule(from: start, to: end, policy: policy)
                slots = entries.map { Slot(id: "\($0.id)", media: $0.media, episode: $0.episode,
                                           date: Date(timeIntervalSince1970: TimeInterval($0.airingAt))) }
            case .dub:
                slots = Self.dubSlots(try await AniSchedule.shared.dubSchedule(), from: start, to: end)
            }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// AniSchedule gives each dub's next episode and its date; dubs air weekly, so the week shown
    /// gets that date moved by whole weeks, with the episode number moved alike.
    static func dubSlots(_ schedule: [AniScheduleDub], from start: Date, to end: Date) -> [Slot] {
        schedule.compactMap { dub -> Slot? in
            guard let media = dub.media?.media, let date = dub.date, let number = dub.episodeNumber else { return nil }
            let weeks = Int((start.timeIntervalSince(date) / (7 * 86_400)).rounded(.up))
            guard let moved = Calendar.current.date(byAdding: .weekOfYear, value: weeks, to: date), moved < end else { return nil }
            let episode = number + weeks
            if episode < 1 || (dub.episodes.map { episode > $0 } ?? false) { return nil }
            if weeks > 0, dub.isDelayed { return nil }
            return Slot(id: "dub-\(media.id)-\(episode)", media: media, episode: episode, date: moved, isDelayed: weeks == 0 && dub.isDelayed)
        }
    }
}

private struct DaySection: View {
    let day: Date
    let slots: [ScheduleView.Slot]

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(day.formatted(.dateTime.weekday(.wide))).font(.title3.bold())
                    .foregroundStyle(isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                Text(day.formatted(.dateTime.month(.abbreviated).day())).foregroundStyle(.secondary)
                if isToday { Text("Today").font(.caption.weight(.semibold)).foregroundStyle(.tint) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                ForEach(slots) { ScheduleCard(slot: $0) }
            }
        }
    }
}

private struct ScheduleCard: View {
    let slot: ScheduleView.Slot
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var isHovered = false

    private var hasAired: Bool { slot.date <= Date() }

    var body: some View {
        Button { BocchiNavigation.shared.show(slot.media) } label: {
            HStack(spacing: 12) {
                AnimeCover(media: slot.media)
                    .frame(width: 56, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text(slot.media.title.display(titleLanguage))
                        .font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if let status = slot.media.mediaListEntry?.status {
                        Label(status.label, systemImage: status.systemImage).font(.caption2).foregroundStyle(.tint)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.quaternary.opacity(isHovered ? 0.8 : 0.4), in: RoundedRectangle(cornerRadius: AppConstants.Layout.cardCornerRadius))
            .opacity(hasAired ? 0.7 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { AnimeContextMenu(media: slot.media) }
    }

    private var detail: String {
        var parts: [String] = []
        if let episode = slot.episode, !slot.media.isMovie {
            parts.append(slot.media.episodes.map { "Ep \(episode) of \($0)" } ?? "Ep \(episode)")
        }
        parts.append(slot.date.formatted(date: .omitted, time: .shortened))
        if slot.isDelayed { parts.append("Delayed") } else if hasAired { parts.append("Aired") }
        return parts.joined(separator: " · ")
    }
}

/// What the release watcher found lately, newest first, each one playable.
private struct NewEpisodesStrip: View {
    let releases: [ReleaseWatcher.Release]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New Episodes").font(.title3.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(releases.prefix(20)) { release in
                        Button { open(release) } label: {
                            HStack(spacing: 10) {
                                ReleaseCover(release: release).frame(width: 40, height: 60).clipShape(RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(release.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                    Text(release.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    Text(release.date, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary)
                                }
                                .frame(width: 190, alignment: .leading)
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: AppConstants.Layout.cardCornerRadius))
                        }
                        .buttonStyle(.plain)
                        .help(release.magnet != nil || release.episodeId != nil ? "Play" : "Show")
                        .contextMenu {
                            if let mediaId = release.mediaId { Button("Show Anime") { BocchiNavigation.shared.show(mediaId: mediaId) } }
                            if let magnet = release.magnet {
                                Button("Copy Magnet Link") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(magnet, forType: .string)
                                }
                            }
                        }
                    }
                }
            }
            .dragToScroll()
        }
    }

    private func open(_ release: ReleaseWatcher.Release) {
        if let magnet = release.magnet { BocchiRouter.shared.play(magnet: magnet) }
        else if let episodeId = release.episodeId { BocchiRouter.shared.play(episodeId: episodeId) }
        else if let mediaId = release.mediaId { BocchiNavigation.shared.show(mediaId: mediaId) }
    }
}

private struct ReleaseCover: View {
    let release: ReleaseWatcher.Release

    var body: some View {
        let placeholder = Rectangle().fill(.secondary.opacity(0.15))
        if let mediaId = release.mediaId, let request = AnimeArtwork.request(id: mediaId, kind: "cover", url: release.coverURL) {
            CachedImage(request) { phase in
                if let image = phase.image { image.resizable().aspectRatio(2 / 3, contentMode: .fill) } else { placeholder }
            }
        } else {
            placeholder.overlay(Image(systemName: "dot.radiowaves.up.forward").foregroundStyle(.secondary))
        }
    }
}
