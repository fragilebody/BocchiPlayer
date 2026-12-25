//
//  AnimeText.swift
//  BocchiPlayer
//
//  How an anime and its episodes are put in words on cards and lines.
//

import Foundation
import KitaCore

/// What a poster says about its anime.
enum AnimePosterCard {
    static func userScore(_ media: ALMedia, isGuest: Bool) -> Double? {
        guard !isGuest, let score = media.mediaListEntry?.score, score > 0 else { return nil }
        return score
    }

    static func subtitle(_ media: ALMedia, withAverage: Bool = true) -> String {
        var parts: [String] = []
        if let format = AniListMapper.formatLabel(media.format) { parts.append(format) }
        if let entry = media.mediaListEntry, let progress = entry.progress, progress > 0, !media.isMovie {
            parts.append("\(progress)/\(media.episodes.map(String.init) ?? "?")")
        } else if let episodes = media.episodes, !media.isMovie {
            parts.append("\(episodes) ep")
        } else if let year = media.seasonYear {
            parts.append(String(year))
        }
        if withAverage, let score = media.averageScore { parts.append("★ \(String(format: "%.1f", Double(score) / 10))") }
        return parts.joined(separator: " · ")
    }

    /// From when it airs: the time left in AniList's answer is from when that was fetched, hours ago maybe.
    static func airingLabel(_ next: ALNextAiring?, now: Date) -> String? {
        guard let next, let airingAt = next.airingAt else { return nil }
        let seconds = airingAt - Int(now.timeIntervalSince1970)
        return seconds > 0 ? "Ep \(next.episode) in \(shortDuration(seconds))" : nil
    }

    static func shortDuration(_ seconds: Int) -> String {
        if seconds >= 86_400 { return "\(seconds / 86_400)d" }
        if seconds >= 3600 { return "\(seconds / 3600)h" }
        return "\(max(1, seconds / 60))m"
    }
}

nonisolated extension ALMedia {
    /// "Ep 11 of 12"; nothing for a film.
    func episodeLabel(_ episode: Int?) -> String? {
        guard let episode, !isMovie else { return nil }
        return episodes.map { "Ep \(episode) of \($0)" } ?? "Ep \(episode)"
    }
}

nonisolated extension ALRelationEdge {
    /// "Side Story"
    var label: String? { relationType?.replacingOccurrences(of: "_", with: " ").capitalized }
}

extension MediaItem {
    /// "12m left" for an episode left in the middle.
    var timeLeft: String? {
        guard !isPlayed, resumePositionSeconds > WatchHistory.viewingThreshold, durationSeconds > resumePositionSeconds else { return nil }
        return "\(max(1, Int(((durationSeconds - resumePositionSeconds) / 60).rounded())))m left"
    }
}

extension LibraryFile {
    /// "10. Title of the Episode"; the file's name when it is no episode.
    func title(_ item: MediaItem?, media: ALMedia?) -> String {
        guard let episode else { return name }
        if media?.isMovie == true { return media?.title.display(BocchiSettings.titleLanguage) ?? name }
        guard let item, item.title != "Episode \(episode)" else { return "Episode \(episode)" }
        return "\(episode). \(item.title)"
    }
}
