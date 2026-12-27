//
//  TMDBModels.swift
//  BocchiPlayer
//
//  The parts of TMDB's answers BocchiPlayer uses: a series with its pictures and cast, a season's
//  episodes, a film. Pictures are paths ("/abc.jpg") on TMDB's image server (`TMDBImage`).
//

import Foundation

nonisolated struct TMDBImageInfo: Codable, Hashable, Sendable {
    var file_path: String
    /// The language of the text in the picture; nil for a picture without text.
    var iso_639_1: String?
    var vote_average: Double?
}

nonisolated struct TMDBImages: Codable, Hashable, Sendable {
    var backdrops: [TMDBImageInfo]?
    var logos: [TMDBImageInfo]?
    /// Only asked for by `TMDBClient.posters(of:key:)`.
    var posters: [TMDBImageInfo]?

    /// The best voted backdrop without text (a logo is drawn over it), else the best voted.
    var bestBackdrop: String? {
        let all = (backdrops ?? []).sorted { ($0.vote_average ?? 0) > ($1.vote_average ?? 0) }
        return (all.first { $0.iso_639_1 == nil } ?? all.first)?.file_path
    }

    /// The best voted logo in English, else Japanese, else one without a language.
    var bestLogo: String? {
        let all = (logos ?? []).sorted { ($0.vote_average ?? 0) > ($1.vote_average ?? 0) }
        for language in ["en", "ja", nil] as [String?] {
            if let logo = all.first(where: { $0.iso_639_1 == language }) { return logo.file_path }
        }
        return nil
    }
}

nonisolated struct TMDBCastMember: Codable, Hashable, Sendable {
    nonisolated struct Role: Codable, Hashable, Sendable {
        var character: String?
    }

    var id: Int
    var name: String
    var profile_path: String?
    /// A film's credit.
    var character: String?
    /// A series' credits, one per character.
    var roles: [Role]?
    var order: Int?

    var characterName: String? {
        let name = character ?? roles?.compactMap(\.character).first { !$0.isEmpty }
        return name?.isEmpty == false ? name : nil
    }
}

nonisolated struct TMDBCredits: Codable, Hashable, Sendable {
    var cast: [TMDBCastMember]?
}

nonisolated struct TMDBSeasonSummary: Codable, Hashable, Sendable {
    var season_number: Int
    var overview: String?
}

nonisolated struct TMDBShow: Codable, Hashable, Sendable {
    var id: Int
    var name: String?
    var overview: String?
    var backdrop_path: String?
    var seasons: [TMDBSeasonSummary]?
    var images: TMDBImages?
    var aggregate_credits: TMDBCredits?

    func season(_ number: Int) -> TMDBSeasonSummary? { seasons?.first { $0.season_number == number } }
}

nonisolated struct TMDBEpisode: Codable, Hashable, Sendable {
    var episode_number: Int
    var name: String?
    var overview: String?
    var still_path: String?
    var runtime: Int?
    var air_date: String?

    /// TMDB's placeholder names ("Episode 9") say nothing a number doesn't.
    var meaningfulName: String? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        if name.wholeMatch(of: /(?i)episode\s*\d+/) != nil || name.wholeMatch(of: /第\s*\d+\s*話/) != nil { return nil }
        return name
    }

    var airDate: Date? { air_date.flatMap(TMDBDate.parse) }
}

nonisolated struct TMDBSeason: Codable, Hashable, Sendable {
    var season_number: Int?
    var overview: String?
    var episodes: [TMDBEpisode]?

    func episode(_ number: Int) -> TMDBEpisode? { episodes?.first { $0.episode_number == number } }

    /// When its last episode aired (or airs); nil when no episode has a date.
    var lastAirDate: Date? { episodes?.compactMap(\.airDate).max() }
}

nonisolated struct TMDBMovie: Codable, Hashable, Sendable {
    var id: Int
    var title: String?
    var overview: String?
    var backdrop_path: String?
    var runtime: Int?
    var images: TMDBImages?
    var credits: TMDBCredits?
}

nonisolated enum TMDBDate {
    /// "yyyy-MM-dd", midnight GMT. One shared format style: a formatter per call was slow.
    static func parse(_ value: String) -> Date? {
        try? day.parse(value)
    }

    private static let day = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
}

/// Pictures on TMDB's image server. Kept in `MediaItem.artwork` as "tmdb:<kind>:/path.jpg"; the
/// size is picked when a view asks for a width (`url(token:pixelWidth:)`).
nonisolated enum TMDBImage {
    /// TMDB serves each kind of picture at its own widths (and the original).
    enum Kind: String, Sendable {
        case backdrop, still, logo, profile, poster

        var widths: [Int] {
            switch self {
            case .backdrop: return [300, 780, 1280]
            case .still: return [92, 185, 300]
            case .logo: return [92, 154, 185, 300, 500]
            case .profile: return [45, 185]
            case .poster: return [342, 500, 780, 1280]
            }
        }
    }

    static let base = "https://image.tmdb.org/t/p/"

    static func token(_ path: String?, _ kind: Kind) -> String? {
        guard var path, path.hasPrefix("/") else { return nil }
        // Some logos are SVG, which ImageIO can't draw; TMDB renders any of them as PNG on request.
        // Done here rather than in the URL: the token is the image's tag in `ImageStore`, so a new
        // token also passes over an SVG file stored before.
        if path.lowercased().hasSuffix(".svg") { path = String(path.dropLast(4)) + ".png" }
        return "tmdb:\(kind.rawValue):\(path)"
    }

    /// Of a picture's address there, so it is fetched at the size it is shown at; nil for one elsewhere.
    static func token(address: String, _ kind: Kind) -> String? {
        guard address.hasPrefix(base), let slash = address.dropFirst(base.count).firstIndex(of: "/") else { return nil }
        return token(String(address[slash...]), kind)
    }

    /// The image URL for a "tmdb:" token, at the smallest size at least `pixelWidth` wide; nil for
    /// anything else.
    static func url(token: String, pixelWidth: Int) -> URL? {
        let parts = token.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "tmdb", let kind = Kind(rawValue: parts[1]) else { return nil }
        return URL(string: base + size(for: pixelWidth, kind) + parts[2])
    }

    static func size(for pixelWidth: Int, _ kind: Kind) -> String {
        kind.widths.first { $0 >= pixelWidth }.map { "w\($0)" } ?? "original"
    }
}
