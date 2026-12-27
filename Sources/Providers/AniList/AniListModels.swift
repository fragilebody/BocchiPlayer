//
//  AniListModels.swift
//  BocchiPlayer
//
//  AniList's GraphQL types, as much of them as BocchiPlayer asks for. Field names are AniList's.
//

import Foundation

nonisolated struct ALTitle: Codable, Hashable, Sendable {
    var romaji: String?
    var english: String?
    var native: String?
    var userPreferred: String?

    /// Every title it has, preferred first, without repeats.
    var all: [String] {
        var seen = Set<String>()
        return [userPreferred, romaji, english, native].compactMap { $0 }.filter { seen.insert($0).inserted }
    }
}

nonisolated struct ALFuzzyDate: Codable, Hashable, Sendable {
    var year: Int?
    var month: Int?
    var day: Int?

    var date: Date? {
        guard let year else { return nil }
        return DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .gmt,
                              year: year, month: month ?? 1, day: day ?? 1).date
    }

    static func from(_ date: Date) -> ALFuzzyDate {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return ALFuzzyDate(year: c.year, month: c.month, day: c.day)
    }
}

nonisolated struct ALCoverImage: Codable, Hashable, Sendable {
    var extraLarge: String?
    var large: String?
    var medium: String?
    /// "#e4a15d"
    var color: String?

    var best: String? { extraLarge ?? large ?? medium }
}

nonisolated struct ALTag: Codable, Hashable, Sendable {
    var name: String
    var rank: Int?
    var isGeneralSpoiler: Bool?
    var isMediaSpoiler: Bool?
}

nonisolated struct ALNextAiring: Codable, Hashable, Sendable {
    var episode: Int
    var airingAt: Int?
    var timeUntilAiring: Int?
}

nonisolated struct ALAiring: Codable, Hashable, Sendable {
    var episode: Int
    var airingAt: Int
}

nonisolated struct ALAiringConnection: Codable, Hashable, Sendable {
    var nodes: [ALAiring]?
}

nonisolated struct ALTrailer: Codable, Hashable, Sendable {
    var id: String?
    var site: String?
}

nonisolated struct ALStreamingEpisode: Codable, Hashable, Sendable {
    var title: String?
    var thumbnail: String?
}

nonisolated enum ALListStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case current = "CURRENT"
    case planning = "PLANNING"
    case completed = "COMPLETED"
    case dropped = "DROPPED"
    case paused = "PAUSED"
    case repeating = "REPEATING"

    var label: String {
        switch self {
        case .current: return "Watching"
        case .planning: return "Planning"
        case .completed: return "Completed"
        case .dropped: return "Dropped"
        case .paused: return "Paused"
        case .repeating: return "Rewatching"
        }
    }

    var systemImage: String {
        switch self {
        case .current: return "play.circle"
        case .planning: return "clock"
        case .completed: return "checkmark.circle"
        case .dropped: return "xmark.circle"
        case .paused: return "pause.circle"
        case .repeating: return "arrow.clockwise"
        }
    }
}

nonisolated struct ALListEntry: Codable, Hashable, Sendable {
    var id: Int
    var status: ALListStatus?
    var progress: Int?
    var `repeat`: Int?
    /// User's rating in their chosen AniList `ScoreFormat` (`0` when unrated).
    var score: Double?
    var updatedAt: Int?
    var startedAt: ALFuzzyDate?
    var completedAt: ALFuzzyDate?
}

/// A related entry (sequel, prequel, side story…), with enough to show a card.
nonisolated struct ALRelationEdge: Codable, Hashable, Sendable {
    var relationType: String?
    var node: ALMediaSummary
}

nonisolated struct ALRelations: Codable, Hashable, Sendable {
    var edges: [ALRelationEdge]?
}

nonisolated struct ALMediaSummary: Codable, Hashable, Sendable, Identifiable {
    var id: Int
    var idMal: Int?
    var type: String?
    var format: String?
    var status: String?
    var episodes: Int?
    var seasonYear: Int?
    var isAdult: Bool?
    var title: ALTitle?
    var coverImage: ALCoverImage?
    var startDate: ALFuzzyDate?
    var endDate: ALFuzzyDate?
    var averageScore: Int?
}

nonisolated struct ALStudios: Codable, Hashable, Sendable {
    struct Studio: Codable, Hashable, Sendable { var name: String }
    var nodes: [Studio]?
}

nonisolated struct ALRecommendations: Codable, Hashable, Sendable {
    struct Node: Codable, Hashable, Sendable { var mediaRecommendation: ALMediaSummary? }
    var nodes: [Node]?
}

/// Where an anime can be watched, and its own pages.
nonisolated struct ALExternalLink: Codable, Hashable, Sendable {
    var site: String?
    var url: String?
}

nonisolated struct ALMedia: Codable, Hashable, Sendable, Identifiable {
    var id: Int
    var idMal: Int?
    var title: ALTitle
    var description: String?
    var startDate: ALFuzzyDate?
    var endDate: ALFuzzyDate?
    /// WINTER, SPRING, SUMMER, FALL
    var season: String?
    var seasonYear: Int?
    /// TV, TV_SHORT, MOVIE, SPECIAL, OVA, ONA, MUSIC
    var format: String?
    /// FINISHED, RELEASING, NOT_YET_RELEASED, CANCELLED, HIATUS
    var status: String?
    var episodes: Int?
    /// Minutes per episode.
    var duration: Int?
    var averageScore: Int?
    var genres: [String]?
    var tags: [ALTag]?
    var isFavourite: Bool?
    var coverImage: ALCoverImage?
    var isAdult: Bool?
    var bannerImage: String?
    var synonyms: [String]?
    var popularity: Int?
    var trending: Int?
    var countryOfOrigin: String?
    var source: String?
    var nextAiringEpisode: ALNextAiring?
    var trailer: ALTrailer?
    var streamingEpisodes: [ALStreamingEpisode]?
    /// Nil where they weren't asked for (the user's lists).
    var externalLinks: [ALExternalLink]?
    var mediaListEntry: ALListEntry?
    var airingSchedule: ALAiringConnection?
    var relations: ALRelations?
    var studios: ALStudios?
    var recommendations: ALRecommendations?

    // Equal only with every field equal: a card's copy lacks much of what the page's has, and views and
    // models that took the two for the same kept the short one.
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var isMovie: Bool { format == "MOVIE" }
    var isAiring: Bool { status == "RELEASING" }
    var isFinished: Bool { status == "FINISHED" }

    /// The highest episode that has aired (or all of them, once finished). Nil when unknown.
    var airedEpisodes: Int? {
        let now = Int(Date().timeIntervalSince1970)
        if let next = nextAiringEpisode {
            // A kept answer may be from before it came out.
            return next.airingAt.map { $0 <= now } == true ? next.episode : max(0, next.episode - 1)
        }
        if status == "NOT_YET_RELEASED" { return 0 }
        let last = airingSchedule?.nodes?.filter { $0.airingAt <= now }.map(\.episode).max()
        // While it airs, `episodes` is how many there will be.
        return isAiring ? last ?? episodes : episodes ?? last
    }

    /// It airs, but when the next episode comes isn't known: only the schedule says which was the last.
    var needsSchedule: Bool { isAiring && nextAiringEpisode == nil && airingSchedule == nil }

    /// The episode count to offer: aired episodes while airing, the total otherwise. Movies have one.
    var playableEpisodeCount: Int {
        if isMovie && (episodes ?? 1) <= 1 { return 1 }
        return airedEpisodes ?? episodes ?? 0
    }

    /// The overview without AniList's HTML.
    var plainDescription: String? {
        guard var text = description, !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, char) in [("&amp;", "&"), ("&quot;", "\""), ("&#039;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&mdash;", "—")] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var summary: ALMediaSummary {
        ALMediaSummary(id: id, idMal: idMal, type: "ANIME", format: format, status: status, episodes: episodes,
                       seasonYear: seasonYear, isAdult: isAdult, title: title, coverImage: coverImage,
                       startDate: startDate, endDate: endDate, averageScore: averageScore)
    }
}

nonisolated struct ALPageInfo: Codable, Hashable, Sendable {
    var hasNextPage: Bool?
    var total: Int?
}

nonisolated enum ALScoreFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case point100 = "POINT_100"
    case point10Decimal = "POINT_10_DECIMAL"
    case point10 = "POINT_10"
    case point5 = "POINT_5"
    case point3 = "POINT_3"

    var maxValue: Double {
        switch self {
        case .point100: return 100
        case .point10Decimal, .point10: return 10
        case .point5: return 5
        case .point3: return 3
        }
    }

    var step: Double {
        switch self {
        case .point10Decimal: return 0.1
        case .point100, .point10, .point5, .point3: return 1
        }
    }

    /// Numeric scales edited with a slider (as opposed to 5 stars or 3 smileys).
    var isSlider: Bool {
        switch self {
        case .point100, .point10Decimal, .point10: return true
        case .point5, .point3: return false
        }
    }

    /// Clamps `value` into `0...maxValue` and snaps it to `step`.
    func normalized(_ value: Double) -> Double {
        let clamped = min(max(value, 0), maxValue)
        if self == .point10Decimal {
            return (clamped * 10).rounded() / 10
        }
        return clamped.rounded()
    }

    /// Display text for a positive score in this format (empty for `.point3`, which renders an icon).
    func formatted(_ score: Double) -> String {
        let s = normalized(score)
        switch self {
        case .point100, .point10: return "\(Int(s.rounded()))"
        case .point10Decimal: return String(format: "%.1f", s)
        case .point5: return "\(Int(s.rounded()))/5"
        case .point3: return ""
        }
    }
}

nonisolated struct ALViewer: Codable, Hashable, Sendable {
    struct Avatar: Codable, Hashable, Sendable { var large: String?; var medium: String? }
    struct Options: Codable, Hashable, Sendable { var titleLanguage: String?; var displayAdultContent: Bool? }
    struct MediaListOptions: Codable, Hashable, Sendable {
        var scoreFormat: String?
        var format: ALScoreFormat { scoreFormat.flatMap(ALScoreFormat.init(rawValue:)) ?? .point10 }
    }
    var id: Int
    var name: String
    var avatar: Avatar?
    var options: Options?
    var mediaListOptions: MediaListOptions?
}

nonisolated struct ALListGroup: Codable, Hashable, Sendable {
    struct Entry: Codable, Hashable, Sendable { var media: ALMedia }
    var status: ALListStatus?
    var entries: [Entry]
}

nonisolated struct ALScheduleEntry: Codable, Hashable, Sendable, Identifiable {
    var id: Int
    var episode: Int
    var airingAt: Int
    var media: ALMedia
}

/// One AniList notification (airing episodes, new related entries).
nonisolated struct ALNotification: Codable, Hashable, Sendable, Identifiable {
    var id: Int
    var type: String?
    var episode: Int?
    var createdAt: Int?
    var media: ALMediaSummary?
}

// MARK: - Search variables

/// What the Search page and the home rows ask AniList for. Nil fields are left out.
nonisolated struct ALSearch: Hashable, Sendable {
    var search: String?
    var sort: [String] = ["POPULARITY_DESC"]
    var season: String?
    var seasonYear: Int?
    var formats: [String]?
    var statuses: [String]?
    var genres: [String]?
    var genresNot: [String]?
    var tags: [String]?
    var tagsNot: [String]?
    var onList: Bool?
    var ids: [Int]?
    var isAdult: Bool?

    var variables: [String: GQLValue] {
        var v: [String: GQLValue] = ["sort": .list(sort.map(GQLValue.string))]
        if let search, !search.isEmpty { v["search"] = .string(search) }
        if let season { v["season"] = .string(season) }
        if let seasonYear { v["seasonYear"] = .int(seasonYear) }
        if let formats, !formats.isEmpty { v["format"] = .list(formats.map(GQLValue.string)) }
        if let statuses, !statuses.isEmpty { v["status"] = .list(statuses.map(GQLValue.string)) }
        if let genres, !genres.isEmpty { v["genre"] = .list(genres.map(GQLValue.string)) }
        if let genresNot, !genresNot.isEmpty { v["genreNot"] = .list(genresNot.map(GQLValue.string)) }
        if let tags, !tags.isEmpty { v["tag"] = .list(tags.map(GQLValue.string)) }
        if let tagsNot, !tagsNot.isEmpty { v["tagNot"] = .list(tagsNot.map(GQLValue.string)) }
        if let onList { v["onList"] = .bool(onList) }
        if let ids { v["ids"] = .list(ids.map(GQLValue.int)) }
        if let isAdult { v["isAdult"] = .bool(isAdult) }
        return v
    }

    /// A stable key for caching.
    var cacheKey: String {
        let data = (try? JSONEncoder.sorted.encode(variables)) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// A GraphQL variable value.
nonisolated enum GQLValue: Encodable, Hashable, Sendable {
    case int(Int)
    case double(Double)
    case string(String)
    case bool(Bool)
    case list([GQLValue])
    case object([String: GQLValue])
    case null

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .list(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    static func date(_ d: ALFuzzyDate?) -> GQLValue {
        guard let d else { return .null }
        return .object(["year": d.year.map(GQLValue.int) ?? .null,
                        "month": d.month.map(GQLValue.int) ?? .null,
                        "day": d.day.map(GQLValue.int) ?? .null])
    }
}

extension JSONEncoder {
    nonisolated static var sorted: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }
}
