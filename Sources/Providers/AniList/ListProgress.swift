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

    /// The change after `episode` was marked unwatched: progress goes back to the episode before it.
    static func afterUnwatching(episode: Int, of media: ALMedia) -> AniListClient.EntryChange? {
        guard let entry = media.mediaListEntry else { return nil }
        let progress = entry.status == .completed ? (media.episodes ?? entry.progress ?? 0) : (entry.progress ?? 0)
        guard progress >= episode else { return nil }
        return AniListClient.EntryChange(status: entry.status == .completed ? .current : entry.status,
                                         progress: max(0, episode - 1))
    }
}
