//
//  AniSchedule.swift
//  BocchiPlayer
//
//  The AniSchedule feeds Shiru reads (github.com/RockinChaos/AniSchedule): episodes as they are
//  released, subbed in Japan and dubbed in English, and the dub airing schedule, which AniList
//  doesn't have. A small manifest says when each feed last changed, so the big feeds are only
//  fetched when it moves.
//

import Foundation

nonisolated enum AniScheduleKind: String, Sendable, CaseIterable {
    case sub, dub

    var manifestKey: String { self == .sub ? "subbed" : "dubbed" }
}

/// One released episode in a feed.
nonisolated struct AniScheduleRelease: Decodable, Hashable, Sendable {
    struct Episode: Decodable, Hashable, Sendable {
        var aired: Int
        var airedAt: String?
        var addedAt: String?
    }
    var id: Int
    var idMal: Int?
    var format: String?
    var duration: Int?
    var episode: Episode

    /// When it showed up in the feed, else when it aired.
    var releasedAt: Date? {
        (episode.addedAt ?? episode.airedAt).flatMap(AniSchedule.date)
    }
}

/// One show in the dub schedule: its next dubbed episode and when.
nonisolated struct AniScheduleDub: Decodable, Hashable, Sendable {
    /// The AniList entry, without its airing schedule (AniSchedule writes those dates as strings).
    struct Wrapper: Decodable, Hashable, Sendable {
        var media: ALMedia?

        init(media: ALMedia?) { self.media = media }

        private struct Fields: Decodable {
            var id: Int
            var idMal: Int?
            var title: ALTitle
            var format: String?
            var genres: [String]?
            var episodes: Int?
            var duration: Int?
            var seasonYear: Int?
            var isAdult: Bool?
            var coverImage: ALCoverImage?
            var bannerImage: String?
        }
        private enum Keys: String, CodingKey { case media }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            guard let f = try container.decodeIfPresent(Fields.self, forKey: .media) else { media = nil; return }
            var media = ALMedia(id: f.id, title: f.title)
            media.idMal = f.idMal
            media.format = f.format
            media.genres = f.genres
            media.episodes = f.episodes
            media.duration = f.duration
            media.seasonYear = f.seasonYear
            media.isAdult = f.isAdult
            media.coverImage = f.coverImage
            media.bannerImage = f.bannerImage
            self.media = media
        }
    }
    var episodeDate: String?
    var episodeNumber: Int?
    var episodes: Int?
    var delayedFrom: String?
    var delayedUntil: String?
    var delayedIndefinitely: Bool?
    var unaired: Bool?
    var media: Wrapper?

    var date: Date? { episodeDate.flatMap(AniSchedule.date) }
    var isDelayed: Bool {
        guard let from = delayedFrom.flatMap(AniSchedule.date), let until = delayedUntil.flatMap(AniSchedule.date) else {
            return delayedIndefinitely == true
        }
        let now = Date()
        return from <= now && until > now
    }
}

nonisolated final class AniSchedule: Sendable {
    static let shared = AniSchedule()

    static let base = URL(string: "https://raw.githubusercontent.com/RockinChaos/AniSchedule/master/raw")!

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// `{"subbed": {"episodes": "<date>", "schedule": "<date>"}, "dubbed": {…}}`
    func manifest() async throws -> [String: [String: String]] {
        try await get("last-updated")
    }

    func releases(_ kind: AniScheduleKind) async throws -> [AniScheduleRelease] {
        try await get("\(kind.rawValue)-episode-feed")
    }

    func dubSchedule() async throws -> [AniScheduleDub] {
        try await get("dub-schedule")
    }

    /// Off the main thread: the episode feeds are 1.7 MB of JSON.
    @concurrent private func get<T: Decodable>(_ name: String) async throws -> T {
        var components = URLComponents(url: Self.base.appendingPathComponent("\(name).json"), resolvingAgainstBaseURL: false)!
        // GitHub's raw cache keeps a file for about 5 minutes; this asks past it, as Shiru does.
        components.queryItems = [URLQueryItem(name: "timestamp", value: String(Int(Date().timeIntervalSince1970 * 1000)))]
        let (data, response) = try await session.data(from: components.url!)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// The feeds hold about 24,000 dates; a new `ISO8601DateFormatter` per date took 2 s on the
    /// main thread. The format style is a value and far quicker.
    static func date(_ string: String) -> Date? {
        try? iso8601.parse(string)
    }

    private static let iso8601 = Date.ISO8601FormatStyle()
}
