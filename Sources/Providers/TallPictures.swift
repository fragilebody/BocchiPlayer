//
//  TallPictures.swift
//  BocchiPlayer
//
//  A picture higher than it is wide, without the title on it, for screens of that shape: a backdrop cut to an
//  iPhone's shows little more than what is between its characters.
//
//  Crunchyroll's goes first: made for phones, with the characters at the top and room for text below. It has one
//  for a whole show, mostly of its newest season, so an older season takes TMDB's poster. The season's own goes
//  before the show's, which may be of any season.
//

import Foundation
import os
import KitaCore

nonisolated struct TallPictures: Sendable {
    static let shared = TallPictures()

    /// The backdrop our server knows for an anime, by where it is at TMDB and what the server is asked. It names
    /// Crunchyroll's id, which most of AniList's links lack.
    typealias Backdrop = @Sendable (ALMedia, TMDBPlacement?, String) async throws -> String?

    private let tmdb: TMDBClient
    private let session: URLSession
    private let placement: TMDBMetadata.Placement
    private let backdrop: Backdrop
    private let kept: KeptAddresses
    /// What was found since the app was opened, also "none": a page's first frame can't wait for a file.
    private let found = OSAllocatedUnfairLock(initialState: [Int: String?]())

    init(tmdb: TMDBClient = .shared, session: URLSession = .uncached, folder: URL? = BackdropClient.defaultFolder,
         placement: @escaping TMDBMetadata.Placement = TMDBMetadata.placed,
         backdrop: @escaping Backdrop = { try await BackdropClient.shared.asked(for: $0, placed: $1, question: $2) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.tmdb = tmdb
        self.session = session
        self.placement = placement
        self.backdrop = backdrop
        kept = KeptAddresses(name: "Tall pictures", file: folder?.appendingPathComponent("tall.json"),
                             ages: .init(found: BocchiConstants.Cache.backdrop, missing: BocchiConstants.Cache.backdropMissing,
                                         standIn: BocchiConstants.Cache.backdropMissing), now: now)
    }

    /// The last answer, also "none"; nil when it hasn't been asked for.
    func inMemory(_ id: Int) -> String?? { found.withLock { $0[id] } }

    /// The address of an anime's picture; nil when there is none, or finding it takes longer than `limit`. It is
    /// then there the next time.
    func address(for media: ALMedia, waitingAtMost limit: Duration = BocchiConstants.TMDB.wait) async -> String? {
        await withTimeLimit(limit) { await find(media) } ?? nil
    }

    /// Whether an answer for `media` stays the same once its page has loaded: a card doesn't know the sequels, which
    /// say which season of several it is. TMDB is asked meanwhile, as its part is the same for all of them.
    func isSettled(for media: ALMedia) async -> Bool {
        if media.relations != nil || media.isMovie { return true }
        guard let placed = try? await placement(media.id) else { return false }
        if placed.isShared { Task { _ = await posters(placed) } }
        return !placed.isShared
    }

    func clearCache() async {
        await kept.clear()
        found.withLock { $0.removeAll() }
    }

    // MARK: - Finding one

    private func find(_ media: ALMedia) async -> String? {
        let placed: TMDBPlacement?
        do { placed = try await placement(media.id) } catch {
            // Without the list it isn't known which season this is.
            return await kept.answer(media.id, .init(keptOnly: true)) { _ in throw error }?.address
        }
        let question = BackdropClient.Question(media, placed).query
        // As for backdrops: a card doesn't know the sequels, so what the page found out is better. The page waits for
        // that, or it would change the picture for one of another season in front of the user.
        let answer = await kept.answer(media.id, question: media.relations == nil ? nil : question, .init(prefersKept: true),
                                       waitsWhenAskedAnew: true) { asked in
            try await ask(asked ?? question, media, placed)
        }
        if let answer { found.withLock { $0[media.id] = .some(answer.address) } }
        return answer?.address
    }

    private func ask(_ question: String, _ media: ALMedia, _ placed: TMDBPlacement?) async throws -> KeptAddresses.Answer {
        // A film's link goes to the show it belongs to.
        if media.isMovie {
            guard let id = placed?.movieID else { return .init(address: nil) }
            return .init(address: try await poster("/3/movie/\(id)", key: "movie-\(id)"))
        }
        let season = Self.value("season", in: question).flatMap(BackdropClient.Question.Season.init)
        var isStandIn = false
        // Together with Crunchyroll: a page waits for this.
        async let posters = posters(placed)
        if season != .older {
            do {
                if let picture = try await crunchyroll(question, media, placed) { return .init(address: picture) }
            } catch { isStandIn = true }
        }
        let (own, show) = await posters
        if let own { return .init(address: own, isStandIn: isStandIn) }
        // The season's own may still come.
        return .init(address: try show.get(), isStandIn: isStandIn || placed?.isShared == true)
    }

    /// The season's and the show's. TMDB may not have the season yet, which isn't told from a failure.
    private func posters(_ placed: TMDBPlacement?) async -> (season: String?, show: Result<String?, any Error>) {
        guard let placed, let id = placed.tvID else { return (nil, .success(nil)) }
        async let season = ownPoster(placed, id)
        async let show = poster("/3/tv/\(id)", key: "tv-\(id)")
        do { return (await season, .success(try await show)) } catch { return (await season, .failure(error)) }
    }

    private func ownPoster(_ placed: TMDBPlacement, _ id: Int) async -> String? {
        guard let number = placed.season else { return nil }
        return try? await poster("/3/tv/\(id)/season/\(number)", key: "tv-\(id)-s\(number)")
    }

    /// The first poster TMDB has without text, which is the best voted.
    private func poster(_ path: String, key: String) async throws -> String? {
        guard tmdb.isEnabled else { return nil }
        guard let posters = await tmdb.posters(of: path, key: key) else { throw URLError(.badServerResponse) }
        return posters.first { $0.iso_639_1 == nil }.flatMap { TMDBImage.token($0.file_path, .poster) }
            .flatMap { TMDBImage.url(token: $0, pixelWidth: Self.width)?.absoluteString }
    }

    private func crunchyroll(_ question: String, _ media: ALMedia, _ placed: TMDBPlacement?) async throws -> String? {
        var id = Self.value("crunchyroll", in: question)
        if id == nil { id = try await backdrop(media, placed, question).flatMap(Self.crunchyrollID) }
        guard let id else { return nil }
        let address = Self.crunchyroll(id, width: Self.width)
        // The picture is made in this size when it is first asked for, so the check gets it ready.
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return address
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
    }

    // MARK: - Addresses

    /// Pixels: the width of the largest iPhone's screen, nearly.
    static let width = 1280

    /// Its upper part, in the shape of a poster: the lower half is mostly one colour.
    static func crunchyroll(_ id: String, width: Int) -> String {
        "https://imgsrv.crunchyroll.com/cdn-cgi/image/fit=cover,gravity=top,format=jpeg,quality=85,width=\(width),height=\(width * 3 / 2)/keyart/\(id)-backdrop_tall"
    }

    static func crunchyrollID(in address: String) -> String? {
        address.firstMatch(of: /\/keyart\/([A-Z0-9]{8,12})-backdrop/).map { String($0.1) }
    }

    private static func value(_ name: String, in question: String) -> String? {
        question.split(separator: "&").first { $0.hasPrefix("\(name)=") }.map { String($0.dropFirst(name.count + 1)) }
    }
}
