//
//  TorrentQueryBuilder.swift
//  BocchiPlayer
//
//  What to ask torrent sources for an episode, as Shiru builds it (common/modules/extensions/
//  handler.js): every title and synonym with their spelling variants, the episode at AniDB and
//  TVDB (matched by air date when the counts differ), and whether to ask for a batch or a movie.
//

import Foundation

nonisolated enum TorrentQueryBuilder {
    /// Every title and synonym (longer than 3 letters), with dashes, quotes and "Season 2" spelt
    /// the other ways people name releases.
    static func titles(_ media: ALMedia) -> [String] {
        var seen = Set<String>()
        var grouped: [String] = []
        for title in media.title.all + (media.synonyms ?? []) where title.count > 3 && seen.insert(title).inserted {
            grouped.append(title)
        }
        var out: [String] = []
        func append(_ title: String) {
            out.append(title)
            if let m = title.firstMatch(of: /(?i)Season (\d)/) {
                out.append(title.replacing(/(?i)Season \d/, with: "S\(m.1)"))
            } else if let m = title.firstMatch(of: /(?i)(\d)(?:nd|rd|th) Season/) {
                out.append(title.replacing(/(?i)(\d)(?:nd|rd|th) Season/, with: "S\(m.1)"))
            }
        }
        for title in grouped {
            let dashless = title.replacingOccurrences(of: "-", with: " ")
            var variants: [String] = []
            for v in [title, dashless, title.replacingOccurrences(of: "'", with: ""), title.replacingOccurrences(of: "\"", with: ""),
                      dashless.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\"", with: "")] where !variants.contains(v) {
                variants.append(v)
            }
            variants.forEach(append)
        }
        var unique = Set<String>()
        return out.filter { unique.insert($0).inserted }
    }

    static func isMovie(_ media: ALMedia) -> Bool {
        if media.format == "MOVIE" { return true }
        let titles = media.title.all.map { $0.lowercased() }
        return media.episodes == 1 && (media.format == "SPECIAL" || media.format == "ONA" || media.format == "OVA")
            && titles.contains { $0.contains("movie") || $0.contains("gekijouban") }
    }

    /// Ask for batches too once the whole show is out (and it has more than one episode).
    static func wantsBatch(_ media: ALMedia) -> Bool {
        media.isFinished && (media.episodes ?? 0) > 1
    }

    /// The AniDB episode matching AniList's `episode`: the same number when the counts agree, else
    /// the one that aired closest to AniList's air date (Shiru's `ALtoAniDBEpisode`).
    static func aniDBEpisode(media: ALMedia, episode: Int, zip: AniZipData?) -> AniZipEpisode? {
        guard let zip, let episodes = zip.episodes, !episodes.isEmpty else { return nil }
        let regular = episodes.filter { Int($0.key) != nil }.map(\.value)
        if (zip.specialCount ?? 0) == 0 || (media.episodes != nil && media.episodes == zip.episodeCount && zip.episode(episode) != nil) {
            return zip.episode(episode)
        }
        let offset = zip.hasZeroEpisode ? 1 : 0
        var airDate: Date?
        if let node = media.airingSchedule?.nodes?.first(where: { $0.episode == episode + offset }) {
            airDate = Date(timeIntervalSince1970: TimeInterval(node.airingAt))
        } else if episode <= 1 || media.episodes == 1 {
            airDate = media.startDate?.date ?? media.endDate?.date
        }
        guard let airDate else { return zip.episode(episode) }
        let dated = regular.compactMap { e in e.airDateValue.map { (e, abs($0.timeIntervalSince(airDate))) } }
        guard let closest = dated.map(\.1).min() else { return zip.episode(episode) }
        return dated.filter { $0.1 == closest }.map(\.0)
            .min { abs(($0.episodeNumber ?? 0) - episode) < abs(($1.episodeNumber ?? 0) - episode) }
    }

    static func query(media: ALMedia, episode: Int, zip: AniZipData?, resolution: String) -> TorrentQuery {
        let mappings = zip?.mappings
        let e = aniDBEpisode(media: media, episode: episode, zip: zip)
        return TorrentQuery(
            anilistId: media.id,
            media: media,
            mappingsA: mappings,
            mappingsE: e,
            anidbAid: mappings?.anidb_id,
            anidbEid: mappings?.anidb_id != nil ? e?.anidbEid : nil,
            tvdbAid: mappings?.thetvdb_id,
            tvdbEid: mappings?.thetvdb_id != nil ? e?.tvdbId : nil,
            imdbAid: mappings?.imdb_id,
            mvdbAid: mappings?.themoviedb_id?.value,
            season: e?.seasonNumber,
            absoluteEpisode: e?.absoluteEpisodeNumber ?? e?.episodeNumber,
            titles: titles(media),
            episode: episode,
            episodeCount: media.episodes ?? media.playableEpisodeCount,
            resolution: resolution
        )
    }
}
