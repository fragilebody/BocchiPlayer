//
//  ListProgress.swift
//  BocchiPlayer
//
//  What watching an episode changes on the user's AniList entry, by Shiru's rules
//  (common/modules/providers/helper.js, `updateEntry`): progress only moves forward, the last
//  episode completes the entry (a rewatch counts once more), and the dates follow.
//

import Foundation

nonisolated enum ListProgress {
    /// The change to send after `episode` was watched, or nil when the entry already says as much.
    static func afterWatching(episode: Int, of media: ALMedia, today: Date = Date()) -> AniListClient.EntryChange? {
        guard media.status != "CANCELLED", episode > 0 else { return nil }
        let isSingle = media.isMovie && (media.episodes ?? 1) <= 1
        let total = media.episodes ?? (isSingle ? 1 : nil)
        if let total, episode > total { return nil }

        let entry = media.mediaListEntry
        let progress = entry?.progress ?? 0
        let wasRepeating = entry?.status == .repeating
        if progress > episode, entry?.status != .completed { return nil }
        if entry?.status == .completed { return nil }
        if progress == episode, episode != total, !isSingle { return nil }

        var change = AniListClient.EntryChange(status: wasRepeating ? .repeating : .current, progress: episode)
        if episode == total, media.status != "NOT_YET_RELEASED" {
            change.status = .completed
            if wasRepeating { change.repeatCount = (entry?.repeat ?? 0) + 1 }
            change.completedAt = ALFuzzyDate.from(today)
        }
        if entry?.startedAt?.year == nil, change.status == .current || change.status == .completed {
            change.startedAt = ALFuzzyDate.from(today)
        }
        if entry?.status == change.status, entry?.progress == change.progress, change.repeatCount == nil { return nil }
        return change
    }

    /// Whether an episode played here at `date` was played after the show was finished: later than the
    /// day it was completed, or than the entry's last change (which a new rating also moves).
    static func isRewatch(startedAt date: Date, of media: ALMedia, calendar: Calendar = .current) -> Bool {
        guard let entry = media.mediaListEntry, entry.status == .completed || entry.status == .repeating else { return false }
        if let changed = entry.updatedAt, date.timeIntervalSince1970 > TimeInterval(changed) { return true }
        guard let done = entry.completedAt, let year = done.year, let month = done.month, let day = done.day,
              let completed = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              let dayAfter = calendar.date(byAdding: .day, value: 1, to: completed) else { return false }
        return date >= dayAfter
    }

    /// The change after `episode` was marked unwatched: progress goes back to the episode before it.
    static func afterUnwatching(episode: Int, of media: ALMedia) -> AniListClient.EntryChange? {
        guard let entry = media.mediaListEntry else { return nil }
        let progress = entry.status == .completed ? (media.episodes ?? entry.progress ?? 0) : (entry.progress ?? 0)
        guard progress >= episode else { return nil }
        return AniListClient.EntryChange(status: entry.status == .completed ? .current : entry.status,
                                         progress: max(0, episode - 1))
    }

    /// The change after the whole show (or film) was marked watched; nil when it already is, so
    /// watching a film again keeps the day it was completed.
    static func afterWatchingAll(of media: ALMedia, today: Date = Date()) -> AniListClient.EntryChange? {
        let entry = media.mediaListEntry
        guard entry?.status != .completed else { return nil }
        return AniListClient.EntryChange(status: .completed,
                                         progress: max(media.episodes ?? media.playableEpisodeCount, entry?.progress ?? 0),
                                         completedAt: .from(today))
    }

    /// The change after the whole show (or film) was marked unwatched.
    static func afterUnwatchingAll(of media: ALMedia) -> AniListClient.EntryChange? {
        guard media.mediaListEntry != nil else { return nil }
        return AniListClient.EntryChange(status: .planning, progress: 0)
    }

    /// The change when a status is picked from the menu; nil for the one it already has.
    static func afterPicking(_ status: ALListStatus, for media: ALMedia, today: Date = Date()) -> AniListClient.EntryChange? {
        let entry = media.mediaListEntry
        guard entry?.status != status else { return nil }
        var change = AniListClient.EntryChange(status: status)
        if status == .completed {
            change.progress = media.episodes
            change.completedAt = .from(today)
        }
        if status == .current, entry?.startedAt?.year == nil { change.startedAt = .from(today) }
        return change
    }

    /// What to ask before marking an episode (or everything, nil) unwatched: nil when it only takes
    /// back the last episode watched. AniList keeps one number, so unmarking an earlier episode
    /// also unmarks every one after it.
    static func unwatchWarning(episode: Int?, of media: ALMedia, title: String) -> String? {
        guard let entry = media.mediaListEntry, let status = entry.status,
              let change = episode.map({ afterUnwatching(episode: $0, of: media) }) ?? afterUnwatchingAll(of: media),
              let progress = change.progress else { return nil }
        let before = status == .completed ? (media.episodes ?? entry.progress ?? 0) : (entry.progress ?? 0)
        let moves = change.status != nil && change.status != status
        guard before - progress > 1 || (status == .completed && moves) else { return nil }
        var text = "This sets \(title) to \(progress)/\(media.episodes.map(String.init) ?? "?") on AniList"
        if moves, let new = change.status { text += " and moves it from \(status.label) to \(new.label)" }
        return text + "."
    }

    /// Whether `change` takes something away from `entry`: progress, being completed or the day it
    /// was, or the rating. Only the user may do that (`AnimeCatalog.save`).
    static func takesAway(_ change: AniListClient.EntryChange, from entry: ALListEntry?) -> Bool {
        guard let entry else { return false }
        if let progress = change.progress, progress < (entry.progress ?? 0) { return true }
        if let score = change.score, (entry.score ?? 0) > 0, score != entry.score { return true }
        if let count = change.repeatCount, count < (entry.repeat ?? 0) { return true }
        guard entry.status == .completed else { return false }
        if let status = change.status, status != .completed { return true }
        return change.completedAt != nil && entry.completedAt?.year != nil && change.completedAt != entry.completedAt
    }
}
