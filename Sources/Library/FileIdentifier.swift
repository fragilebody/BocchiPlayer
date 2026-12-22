//
//  FileIdentifier.swift
//  BocchiPlayer
//
//  Which anime and episode a video is, from its name. An anime is only taken when the title leaves no
//  doubt: playing a file moves the user's AniList progress. The numbers in a name count a TV season,
//  or on from the show's first episode, where AniList counts each entry from 1; ani.zip has both.
//

import Foundation

nonisolated struct FileIdentifier: Sendable {
    /// AniList's answers to a title.
    var search: @Sendable (String) async throws -> [ALMedia]
    /// An entry with its related ones.
    var media: @Sendable (Int) async throws -> ALMedia
    var aniZip: @Sendable (ALMedia) async -> AniZipData?

    struct Match: Codable, Hashable, Sendable {
        var mediaId: Int
        /// AniList's number. Nil for an extra, or a number that fits nowhere.
        var episode: Int?
    }

    static func live(_ catalog: AnimeCatalog) -> FileIdentifier {
        FileIdentifier(search: { title in
            var search = ALSearch(search: title, sort: ["SEARCH_MATCH"])
            if !BocchiSettings.showAdult { search.isAdult = false }
            if catalog.cachedSearch(search, perPage: 15) == nil { try await pace.wait() }
            return try await catalog.search(search, perPage: 15).media
        }, media: { try await catalog.media($0) }, aniZip: { await catalog.aniZip.data(anilistId: $0.id, malId: $0.idMal) })
    }

    /// AniList allows 30 requests a minute. A large folder has more shows than that, and the pages the
    /// user opens meanwhile shouldn't wait for them.
    private actor Pace {
        private var free = 8
        private var next = ContinuousClock.now

        func wait() async throws {
            if free > 0 { free -= 1; return }
            next = max(next, .now) + .seconds(4)
            try await Task.sleep(until: next, clock: .continuous)
        }
    }

    private static let pace = Pace()

    // MARK: - One show's files

    /// Where the files of one show (`FileName.show`) belong.
    /// - Parameters:
    ///   - mediaId: The anime, when it is known: the torrent was for it, or the user chose it.
    ///   - followed: The user's lists.
    /// - Returns: Nothing for files whose anime is in doubt.
    func matches(_ names: Set<FileName>, mediaId: Int?, followed: FollowedTitles) async throws -> [FileName: Match] {
        guard let first = names.first else { return [:] }
        var base: ALMedia
        var namesSeason = false
        if let mediaId {
            base = try await media(mediaId)
        } else {
            guard let found = try await anime(of: first, hasNumbers: names.contains { $0.episode != nil }, followed: followed) else { return [:] }
            (base, namesSeason) = found
        }
        let start = Entry(media: base, zip: await aniZip(base))
        var chain: [Entry]?
        // Known to be this anime's, but counted from the show's first episode: a low number is then an
        // earlier season's, not this one's.
        let runsOn = mediaId != nil && names.contains { name in
            name.season == nil && name.kind == .episode && !start.has((name.episode ?? 1) + start.offset)
        }
        var out: [FileName: Match] = [:]
        for name in names {
            if name.kind == .extra {
                out[name] = Match(mediaId: base.id)
                continue
            }
            // An OVA's numbers are its own.
            let season = name.kind == .special ? nil : name.season
            if runsOn, season == nil, name.kind == .episode, let number = name.episode, start.lowestAbsolute ?? 0 > number {
                continue
            }
            if let match = Self.place(name.episode, season: season, in: [start], namesSeason: namesSeason) {
                out[name] = match
                continue
            }
            if name.episode != nil, name.kind == .episode {
                if chain == nil { chain = [start] + (try await sequels(of: base)) }
                if let match = Self.place(name.episode, season: season, in: chain!, namesSeason: namesSeason) {
                    out[name] = match
                    continue
                }
            }
            // It is known to be this anime's, whatever its number means.
            if mediaId != nil { out[name] = Match(mediaId: base.id) }
        }
        return out
    }

    // MARK: - Which anime

    /// The user's anime by title, to find a file's without asking.
    struct FollowedTitles: Sendable {
        fileprivate var byTitle: [String: [ALMedia]] = [:]

        init(_ media: [ALMedia] = []) {
            for media in media {
                for title in Set(StreamMatcher.titles(of: media).map(FileName.normalized)) where !title.isEmpty {
                    byTitle[title, default: []].append(media)
                }
            }
        }
    }

    /// - Returns: The entry, and whether its own title has the season the file names (its numbers then
    ///   start at 1).
    private func anime(of name: FileName, hasNumbers: Bool, followed: FollowedTitles) async throws -> (ALMedia, Bool)? {
        guard let title = name.title else { return nil }
        let wanted = Wanted(title: title, year: name.year, hasNumbers: hasNumbers)
        let seasonal = name.season.map { $0 > 1 ? Self.seasonTitles(title, $0).map { Wanted(title: $0, year: name.year, hasNumbers: hasNumbers) } : [] } ?? []
        for wanted in seasonal {
            if let match = Self.exact(followed.byTitle[wanted.key] ?? [], wanted) { return (match, true) }
        }
        if name.kind != .special, let match = Self.exact(followed.byTitle[wanted.key] ?? [], wanted) { return (match, false) }
        guard name.isRelease else { return nil }
        let found = try await search(title)
        for wanted in seasonal {
            if let match = Self.exact(found, wanted) { return (match, true) }
        }
        // A tie AniList can't settle, the user's lists may.
        let known = Set((followed.byTitle[wanted.key] ?? []).map(\.id))
        if let match = Self.exact(found, wanted) ?? Self.exact(found.filter { known.contains($0.id) }, wanted) { return (match, false) }
        // Its season is in doubt too when the title is.
        guard name.kind != .special else { return nil }
        return Self.close(found, wanted).map { ($0, false) }
    }

    struct Wanted {
        var title: String
        var year: Int?
        var hasNumbers: Bool
        var key: String { FileName.normalized(title) }
    }

    static func seasonTitles(_ title: String, _ season: Int) -> [String] {
        let ordinal = season == 2 ? "2nd" : season == 3 ? "3rd" : "\(season)th"
        return ["\(title) Season \(season)", "\(title) \(ordinal) Season", "\(title) \(season)"]
    }

    /// The one entry with just this title. Several (a remake, a film named like its show) are told
    /// apart by the year, by whether the files are numbered, and by punctuation ("K-On!", "K-On!!").
    static func exact(_ media: [ALMedia], _ wanted: Wanted) -> ALMedia? {
        var left = unique(media).filter { m in
            m.format != "MUSIC" && StreamMatcher.titles(of: m).contains { FileName.normalized($0) == wanted.key }
        }
        if let year = wanted.year {
            let sameYear = left.filter { WatchlistFilters.year(of: $0) == year }
            // A disc release's year can be one off, but not a remake's.
            left = sameYear.isEmpty ? left.filter { abs((WatchlistFilters.year(of: $0) ?? year) - year) <= 1 } : sameYear
        }
        func narrow(_ keep: (ALMedia) -> Bool) {
            let kept = left.filter(keep)
            if left.count > 1, !kept.isEmpty { left = kept }
        }
        narrow { ($0.format == "MOVIE") == !wanted.hasNumbers }
        narrow { m in StreamMatcher.titles(of: m).contains { $0.caseInsensitiveCompare(wanted.title) == .orderedSame } }
        // A synonym that is another show's title.
        narrow { m in m.title.all.contains { FileName.normalized($0) == wanted.key } }
        return left.count == 1 ? left[0] : nil
    }

    /// The one entry whose title differs only in spelling, or goes on after the file's ("Sekai Saikyou
    /// no Majo" for "Sekai Saikyou no Majo: …"), never in what tells seasons and films apart.
    static func close(_ media: [ALMedia], _ wanted: Wanted) -> ALMedia? {
        var candidates = unique(media).filter { $0.format != "MUSIC" && (($0.format == "MOVIE") == !wanted.hasNumbers) }
        if let year = wanted.year { candidates = candidates.filter { abs((WatchlistFilters.year(of: $0) ?? year) - year) <= 1 } }
        let words = Self.words(wanted.title)
        let similar = candidates.filter { m in
            StreamMatcher.titles(of: m).contains { title in
                StreamMatcher.similarity(title, wanted.title) >= 0.9
                    && Self.words(title).symmetricDifference(words).allSatisfy { !Self.marksSeason($0) }
            }
        }
        if !similar.isEmpty { return similar.count == 1 ? similar[0] : nil }
        guard wanted.key.count >= 8 else { return nil }
        let longer = candidates.filter { m in
            m.title.all.contains { title in
                guard let colon = title.firstMatch(of: /\s*[:：~〜–—]\s*|\s-\s/) else { return false }
                return FileName.normalized(String(title[..<colon.range.lowerBound])) == wanted.key
                    && Self.words(title).allSatisfy { !Self.marksSeason($0) }
            }
        }
        return longer.count == 1 ? longer[0] : nil
    }

    private static func unique(_ media: [ALMedia]) -> [ALMedia] {
        var seen = Set<Int>()
        return media.filter { seen.insert($0.id).inserted }
    }

    private static func words(_ title: String) -> Set<String> {
        Set(StreamMatcher.normalized(title).split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private static func marksSeason(_ word: String) -> Bool {
        word.contains(where: \.isNumber) || ["season", "part", "cour", "movie", "film", "ova", "special", "specials", "final"].contains(word)
            || word.wholeMatch(of: /i{1,3}|iv|vi{0,3}|ix|x/) != nil
    }

    // MARK: - Which episode

    struct Entry: Sendable {
        var media: ALMedia
        var zip: AniZipData?

        /// Files count an episode 0 that AniList has as 1.
        var offset: Int { zip?.hasZeroEpisode == true ? 1 : 0 }

        func number(where matches: (AniZipEpisode) -> Bool) -> Int? {
            zip?.episodes?.compactMap { key, episode in Int(key).flatMap { matches(episode) ? $0 + offset : nil } }.min()
        }

        var lowestAbsolute: Int? { zip?.episodes?.compactMap { Int($0.key) == nil ? nil : $0.value.absoluteEpisodeNumber }.min() }

        var hasSeasonNumbers: Bool { zip?.episodes?.contains { Int($0.key) != nil && $0.value.seasonNumber != nil } ?? false }

        func has(_ number: Int) -> Bool { number >= 1 && media.episodes.map { number <= $0 } ?? true }
    }

    /// The entry and episode a file's number means. `entries` are a show's, in order; the first is
    /// the one the title gave.
    static func place(_ number: Int?, season: Int?, in entries: [Entry], namesSeason: Bool) -> Match? {
        guard let first = entries.first else { return nil }
        guard let number else {
            return first.media.isMovie || first.media.episodes == 1 ? Match(mediaId: first.media.id, episode: 1) : nil
        }
        if let season {
            for entry in entries {
                if let episode = entry.number(where: { $0.seasonNumber == season && $0.episodeNumber == number }), entry.has(episode) {
                    return Match(mediaId: entry.media.id, episode: episode)
                }
            }
            if season > 1, !namesSeason {
                // Without TV numbers, the entries stand for the seasons.
                guard entries.count >= season, !entries.contains(where: \.hasSeasonNumbers) else { return nil }
                let entry = entries[season - 1]
                return entry.has(number + entry.offset) ? Match(mediaId: entry.media.id, episode: number + entry.offset) : nil
            }
        }
        if first.has(number + first.offset) { return Match(mediaId: first.media.id, episode: number + first.offset) }
        // It goes on counting from an earlier season.
        for entry in entries {
            if let episode = entry.number(where: { $0.absoluteEpisodeNumber == number }), entry.has(episode) {
                return Match(mediaId: entry.media.id, episode: episode)
            }
        }
        var before = 0
        for entry in entries {
            if entry.has(number - before) { return Match(mediaId: entry.media.id, episode: number - before) }
            guard let count = entry.media.episodes else { return nil }
            before += count
        }
        return nil
    }

    /// The seasons after `media`, following AniList's sequels. Films between them are passed over.
    private func sequels(of media: ALMedia) async throws -> [Entry] {
        var current = media.relations == nil ? try await self.media(media.id) : media
        var seen: Set<Int> = [media.id]
        var out: [Entry] = []
        for _ in 0..<15 {
            let next = (current.relations?.edges ?? []).filter { $0.relationType == "SEQUEL" && !seen.contains($0.node.id) }.map(\.node)
            guard let node = next.first(where: { Self.isSeries($0.format) }) ?? next.first else { break }
            seen.insert(node.id)
            current = try await self.media(node.id)
            if Self.isSeries(current.format) { out.append(Entry(media: current, zip: await aniZip(current))) }
        }
        return out
    }

    private static func isSeries(_ format: String?) -> Bool { ["TV", "TV_SHORT", "ONA"].contains(format ?? "") }
}
