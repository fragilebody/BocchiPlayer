//
//  EpisodeFileMapper.swift
//  BocchiPlayer
//
//  Which file of a torrent is the episode wanted (Shiru's MediaHandler and AnimeResolver): file
//  names are parsed with Anitomy (the torrent's name stands in when a file's own says too little),
//  openings and endings are skipped, and episode numbers counted from the show's very first season
//  (absolute numbering, as many batches use) are matched too.
//

import Foundation
import Anitomy
import TorrentKit

nonisolated enum EpisodeFileMapper {
    struct Candidate: Equatable, Sendable {
        var index: Int
        var path: String
        var size: Int64
        var episodes: [Int]
        var season: Int?
    }

    /// Kinds of extra a batch carries that are never an episode.
    private static let extras = ["NCOP", "NCED", "OP", "ED", "PV", "CM", "PREVIEW", "TRAILER", "MENU", "SP", "OVA", "OAD", "SPECIAL"]

    static func candidates(_ files: [TorrentFile], torrentName: String?) -> [Candidate] {
        TorrentService.videoFiles(in: files).compactMap { file in
            let name = (file.path as NSString).lastPathComponent
            var parsed = Anitomy.parse(name)
            if parsed.episodes.isEmpty, let torrentName {
                parsed = Anitomy.parse(torrentName + " " + name)
            }
            let types = parsed.types.map { $0.uppercased() }
            let folder = (file.path as NSString).deletingLastPathComponent.lowercased()
            let isExtra = types.contains { t in extras.contains { t.hasPrefix($0) } }
                || name.range(of: #"(?i)\b(NC)?(OP|ED)\d*\b|creditless|\bmenu\b"#, options: .regularExpression) != nil && parsed.episodes.isEmpty
                || folder.contains("extra") || folder.contains("special") || folder.contains("bonus") || folder.contains("nced") || folder.contains("ncop")
            guard !isExtra else { return nil }
            var numbers = parsed.episodes.compactMap { Double($0) }.filter { $0 == $0.rounded() }.map { Int($0) }
            if let range = parsed.episodeRange { numbers = Array(range) }
            return Candidate(index: file.index, path: file.path, size: file.size, episodes: numbers, season: parsed.season)
        }
    }

    /// The file for `episode`, or nil when the torrent seems not to have it.
    /// - Parameters:
    ///   - absolute: The episode counted from the show's first season (ani.zip), for batches numbered that way.
    ///   - season: The season the episode belongs to, to tell apart files of several seasons.
    ///   - episodeCount: How many episodes the entry has; a lone file plays as any episode of a one-episode entry.
    ///   - numbered: A lone file whose name gives no episode is not taken for this one. The torrent was
    ///     found for some episode; when that may not be this one (a torrent played before), it can't stand in.
    static func file(for episode: Int, absolute: Int?, season: Int?, episodeCount: Int?, zeroEpisode: Bool,
                     files: [TorrentFile], torrentName: String?, numbered: Bool = false) -> TorrentFile? {
        let all = candidates(files, torrentName: torrentName)
        guard !all.isEmpty else { return nil }
        if all.count == 1 {
            let only = all[0]
            if (only.episodes.isEmpty && !numbered) || only.episodes.contains(episode) || only.episodes.contains(absolute ?? -1) || episodeCount == 1 {
                return files.first { $0.index == only.index }
            }
        }
        let wanted = zeroEpisode ? episode - 1 : episode
        func pick(_ list: [Candidate]) -> Candidate? {
            guard !list.isEmpty else { return nil }
            if let season, let same = list.first(where: { $0.season == season }) { return same }
            // Several versions of one episode: the largest.
            return list.max { $0.size < $1.size }
        }
        let single = all.filter { $0.episodes.count == 1 }
        if let match = pick(single.filter { $0.episodes[0] == wanted }) {
            return files.first { $0.index == match.index }
        }
        if let absolute, absolute != episode, let match = pick(single.filter { $0.episodes[0] == absolute }) {
            return files.first { $0.index == match.index }
        }
        // Numbers that run on from earlier seasons, with no season in the names: the n-th file.
        let numbered = single.sorted { $0.episodes[0] < $1.episodes[0] }
        if let count = episodeCount, numbered.count == count, episode >= 1, episode <= count {
            return files.first { $0.index == numbered[episode - 1].index }
        }
        // Nothing parsed: the n-th video in name order, when the count fits.
        let byName = all.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        if all.allSatisfy({ $0.episodes.isEmpty }), let count = episodeCount, byName.count == count, episode >= 1, episode <= count {
            return files.first { $0.index == byName[episode - 1].index }
        }
        return nil
    }
}
