//
//  Schedule.swift
//  BocchiPlayer
//
//  The airing schedule's episodes (Japanese airings from AniList, English dubs from AniSchedule), and which
//  of them the user has watched.
//

import Foundation
import Observation
import KitaCore

enum Schedule {
    enum Mode: String, CaseIterable { case sub = "Subbed", dub = "Dubbed" }

    /// The beginnings of a week's days. Each is looked up: where clocks change at midnight, one begins at 1:00.
    static func week(_ offset: Int, now: Date = Date(), calendar: Calendar = .current) -> [Date] {
        let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: 7 * offset + $0, to: start) }
            .map { calendar.startOfDay(for: $0) }
    }

    /// The user has no lists as a guest, so the button that asks for them is ignored.
    static func showsOnlyListed(onListOnly: Bool, isGuest: Bool) -> Bool { onListOnly && !isGuest }

    /// What airs from `start` to `end`.
    static func slots(_ mode: Mode, from start: Date, to end: Date, policy: CachePolicy) async throws -> [ScheduleSlot] {
        switch mode {
        case .sub:
            let entries = try await AnimeCatalog.shared.schedule(from: start, to: end, policy: policy)
            return entries.map { ScheduleSlot(id: "\($0.id)", media: $0.media, episode: $0.episode,
                                              date: Date(timeIntervalSince1970: TimeInterval($0.airingAt))) }
        case .dub:
            return ScheduleSlot.dubs(try await AniSchedule.shared.dubSchedule(), from: start, to: end)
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
