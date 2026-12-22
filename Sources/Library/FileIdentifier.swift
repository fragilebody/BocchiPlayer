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
    /// Nil when ani.zip has nothing about it. Not reaching it is an error: without its numbers a match could be wrong, and it is kept.
    var aniZip: @Sendable (ALMedia) async throws -> AniZipData?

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
        }, media: { try await catalog.media($0) }, aniZip: { try await catalog.aniZip.answer(anilistId: $0.id, malId: $0.idMal) })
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
    ///   - isChosen: The user chose it. A torrent's anime is only a hint: a batch can hold other seasons.
    ///   - followed: The user's lists.
    /// - Returns: Nothing for files whose anime is in doubt.
    func matches(_ names: Set<FileName>, mediaId: Int?, isChosen: Bool = false, followed: FollowedTitles) async throws -> [FileName: Match] {
        // One stands for the show: always the same, and one that may be looked up if there is any.
        guard let first = names.min(by: { ($0.isRelease ? 0 : 1, $0.title ?? "", $0.episode ?? .max) < ($1.isRelease ? 0 : 1, $1.title ?? "", $1.episode ?? .max) })
        else { return [:] }
        var base: ALMedia
        // Its numbers are the entry's own, whatever the TV databases count.
        var namesSeason = isChosen
        if let mediaId {
            base = try await media(mediaId)
        } else {
            guard let found = try await anime(of: first, hasNumbers: names.contains { $0.episode != nil }, followed: followed) else { return [:] }
            (base, namesSeason) = found
        }
        let start = Entry(media: base, zip: try await aniZip(base))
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
            if name.kind == .special, !Self.isSpecial(base.format) {
                // No episode of a series, whatever its number.
                if isChosen { out[name] = Match(mediaId: base.id) }
                continue
            }
            if mediaId != nil, !isChosen, let part = name.part, part > 1, start.isFollowed(byPart: part) { continue }
            // An OVA's numbers are its own, but for the TV databases' "season 0".
            let season = name.kind == .special && name.season != 0 ? nil : name.season
            if runsOn, season == nil, name.kind == .episode, let number = name.episode, start.lowestAbsolute ?? 0 > number {
                continue
            }
            // The rest of that season is another entry, though its files share the choice.
            if isChosen, name.part == nil, let season, let number = name.episode, let first = start.first(ofSeason: season), number < first {
                out[name] = Match(mediaId: base.id)
                continue
            }
            if let match = Self.place(name.episode, season: season, in: [start], namesSeason: namesSeason, isTitled: mediaId == nil) {
                out[name] = match
                continue
            }
            if name.episode != nil, name.kind == .episode {
                if chain == nil { chain = try await seasons(from: start) }
                if let match = Self.place(name.episode, season: season, in: chain!, namesSeason: namesSeason, isTitled: mediaId == nil) {
                    out[name] = match
                    continue
                }
            }
            // It is known to be this anime's, whatever its number means; not if it names a season this isn't.
            if mediaId != nil, isChosen || season == nil { out[name] = Match(mediaId: base.id) }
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

    /// - Returns: The entry, and whether its own title has the season or part the file names (its
    ///   numbers then start at 1).
    private func anime(of name: FileName, hasNumbers: Bool, followed: FollowedTitles) async throws -> (ALMedia, Bool)? {
        guard let title = name.title else { return nil }
        func wanted(_ title: String) -> Wanted { Wanted(title: title, year: name.year, hasNumbers: hasNumbers) }
        // A series' special is an entry of its own, never an episode of the series.
        func fits(_ media: [ALMedia]) -> [ALMedia] { name.kind == .special ? media.filter { Self.isSpecial($0.format) } : media }
        let plain = wanted(title)
        var named = name.season.map { $0 > 1 ? Self.seasonTitles(title, $0) : [] } ?? []
        // A later part has to be named: without it the title is the first part's.
        let needsName = (name.part ?? 1) > 1
        if let part = name.part {
            let parts = (named.isEmpty ? [title] : named).flatMap { Self.partTitles($0, part) }
            named = needsName ? parts : parts + named
        }
        // Anitomy leaves the word in the title, AniList mostly doesn't have it.
        if name.kind == .special {
            let bare = title.replacing(/(?i)[\s._-]+(OVA|OAD|SP|Specials?)$/, with: "")
            if bare != title { named.append(bare) }
        }
        for title in named {
            if let match = Self.exact(fits(followed.byTitle[wanted(title).key] ?? []), wanted(title)) { return (match, true) }
        }
        if !needsName, let match = Self.exact(fits(followed.byTitle[plain.key] ?? []), plain) { return (match, false) }
        guard name.isRelease else { return nil }
        let found = fits(try await search(needsName ? "\(title) Part \(name.part ?? 2)" : title))
        for title in named {
            if let match = Self.exact(found, wanted(title)) { return (match, true) }
        }
        guard !needsName else { return nil }
        // A tie AniList can't settle, the user's lists may.
        let known = Set((followed.byTitle[plain.key] ?? []).map(\.id))
        if let match = Self.exact(found, plain) ?? Self.exact(found.filter { known.contains($0.id) }, plain) { return (match, false) }
        // Its season is in doubt too when the title is.
        guard name.kind != .special else { return nil }
        return Self.close(found, plain).map { ($0, false) }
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

    static func partTitles(_ title: String, _ part: Int) -> [String] {
        let roman = part <= 5 ? ["I", "II", "III", "IV", "V"][max(part, 1) - 1] : "\(part)"
        let ordinal = part == 1 ? "1st" : part == 2 ? "2nd" : part == 3 ? "3rd" : "\(part)th"
        return ["\(title) Part \(part)", "\(title) Cour \(part)", "\(title) Part \(roman)", "\(title) \(ordinal) Cour"]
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

    static func words(_ title: String) -> Set<String> {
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

        /// The regular episodes, by AniList's number.
        private var episodes: [(number: Int, episode: AniZipEpisode)] {
            (zip?.episodes ?? [:]).compactMap { key, episode in Int(key).map { ($0 + offset, episode) } }
        }

        func number(where matches: (AniZipEpisode) -> Bool) -> Int? { episodes.filter { matches($0.episode) }.map(\.number).min() }

        var lowestAbsolute: Int? { episodes.compactMap(\.episode.absoluteEpisodeNumber).min() }

        var hasSeasonNumbers: Bool { episodes.contains { $0.episode.seasonNumber != nil } }

        /// The last episode ani.zip has of a TV season, by AniList's number and the TV season's.
        func last(ofSeason season: Int) -> (number: Int, inSeason: Int)? {
            episodes.compactMap { item in item.episode.seasonNumber == season ? item.episode.episodeNumber.map { (item.number, $0) } : nil }
                .max { $0.1 < $1.1 }
        }

        /// The first number it has in a TV season.
        func first(ofSeason season: Int) -> Int? {
            episodes.compactMap { $0.episode.seasonNumber == season ? $0.episode.episodeNumber : nil }.min()
        }

        /// While AniList doesn't say how many there will be: what has aired or is announced, and a
        /// little more, as either can be a few hours behind.
        func has(_ number: Int) -> Bool {
            guard number >= 1 else { return false }
            if let count = media.episodes { return number <= count }
            guard let known = [media.airedEpisodes, episodes.map(\.number).max()].compactMap({ $0 }).max() else { return true }
            return number <= known + 2
        }

        /// Whether nothing comes before it. Nil while its relations aren't known.
        var isFirstSeason: Bool? {
            (media.relations?.edges).map { edges in !edges.contains { $0.relationType == "PREQUEL" && FileIdentifier.isSeries($0.node.format ?? "TV") } }
        }

        /// Whether its title is only a part of a season's.
        var isPart: Bool {
            media.title.all.contains { title in FileIdentifier.words(title).contains { $0 == "part" || $0 == "cour" } }
        }

        func isFollowed(byPart part: Int) -> Bool {
            let endings = FileIdentifier.partTitles("", part).map(FileName.normalized)
            return (media.relations?.edges ?? []).contains { edge in
                edge.relationType == "SEQUEL" && (edge.node.title?.all ?? []).contains { title in endings.contains { FileName.normalized(title).hasSuffix($0) } }
            }
        }
    }

    /// The entry and episode a file's number means. `entries` are a show's, in order; the first is
    /// the one the title gave.
    /// - Parameter isTitled: The file has the first entry's own title, so its numbers are likely that entry's.
    static func place(_ number: Int?, season: Int?, in entries: [Entry], namesSeason: Bool, isTitled: Bool = false) -> Match? {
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
            // An episode ani.zip doesn't have yet goes on from the last it has.
            if season > 0, let entry = entries.last(where: { $0.last(ofSeason: season) != nil }), let last = entry.last(ofSeason: season),
               number > last.inSeason, entry.has(last.number + number - last.inSeason) {
                return Match(mediaId: entry.media.id, episode: last.number + number - last.inSeason)
            }
            if !namesSeason {
                // The TV databases' own order of specials, which only they know.
                if season == 0 { return nil }
                // Any other season isn't one of these entries.
                if entries.contains(where: \.hasSeasonNumbers) { return nil }
                if season > 1 {
                    // Without TV numbers, the entries stand for the seasons: from the first one, and none split in parts.
                    guard first.isFirstSeason == true, entries.count >= season, !entries.prefix(season).contains(where: \.isPart) else { return nil }
                    let entry = entries[season - 1]
                    return entry.has(number + entry.offset) ? Match(mediaId: entry.media.id, episode: number + entry.offset) : nil
                }
                if first.isFirstSeason == false { return nil }
            }
        }
        // With no count to go by, "15" may as well go on from the season before.
        if season == nil, first.media.episodes == nil, !(isTitled && number <= first.media.airedEpisodes ?? 0), let episode = first.number(where: { $0.absoluteEpisodeNumber == number }) {
            return Match(mediaId: first.media.id, episode: episode)
        }
        if first.has(number + first.offset) { return Match(mediaId: first.media.id, episode: number + first.offset) }
        // It goes on counting from an earlier season, unless it says which it is of.
        // Nor from a film: what follows one counts from 1.
        guard (season ?? 1) == 1, !first.media.isMovie else { return nil }
        for entry in entries {
            if let episode = entry.number(where: { $0.absoluteEpisodeNumber == number }), entry.has(episode) {
                return Match(mediaId: entry.media.id, episode: episode)
            }
        }
        guard first.isFirstSeason == true else { return nil }
        var before = 0
        for entry in entries {
            if entry.has(number - before) { return Match(mediaId: entry.media.id, episode: number - before) }
            guard let count = entry.media.episodes else { return nil }
            before += count
        }
        return nil
    }

    /// An entry and the seasons after it, following AniList's sequels. Films between them are passed over.
    private func seasons(from start: Entry) async throws -> [Entry] {
        var first = start
        if first.media.relations == nil { first.media = try await media(start.media.id) }
        var current = first.media
        var seen: Set<Int> = [current.id]
        var out = [first]
        for _ in 0..<15 {
            let next = (current.relations?.edges ?? []).filter { $0.relationType == "SEQUEL" && !seen.contains($0.node.id) }.map(\.node)
            guard let node = next.first(where: { Self.isSeries($0.format) }) ?? next.first else { break }
            seen.insert(node.id)
            current = try await self.media(node.id)
            if Self.isSeries(current.format) { out.append(Entry(media: current, zip: try await aniZip(current))) }
        }
        return out
    }

    /// Not ONA: many series are only shown online.
    private static func isSpecial(_ format: String?) -> Bool { ["OVA", "SPECIAL"].contains(format ?? "") }

    static func isSeries(_ format: String?) -> Bool { ["TV", "TV_SHORT", "ONA"].contains(format ?? "") }
}
