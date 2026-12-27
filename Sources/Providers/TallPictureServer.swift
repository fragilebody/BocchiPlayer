//
//  TallPictureServer.swift
//  BocchiPlayer
//
//  Our server's part in `TallPictures`: it remembers which tall picture each anime uses, so a page asks one question
//  instead of several. Which of a show's posters is of a season only an app can see (`SeasonPosters`): the first one that
//  did says so, for everyone after it.
//

import Foundation
import KitaCore
import os

nonisolated struct TallPictureServer: Sendable {
    struct Reply: Decodable, Sendable {
        var url: String?
        /// `cover`: no poster is of this season.
        var from: String?
        var isFinal: Bool
        /// Whether the server doesn't know which poster is of this season.
        var compare: Bool?
    }

    private struct Match: Encodable {
        var anilist, tv: String
        var tvSeason: String?
        var path: String?

        func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(anilist, forKey: .anilist)
            try values.encode(tv, forKey: .tv)
            try values.encodeIfPresent(tvSeason, forKey: .tvSeason)
            // Also when there is none: that says no poster is of the season.
            try values.encode(path, forKey: .path)
        }

        enum CodingKeys: CodingKey { case anilist, tv, tvSeason, path }
    }

    private let address: URL?
    private let session: URLSession
    /// By the question: a page and its card ask at once.
    private let running = OSAllocatedUnfairLock(initialState: [URL: Task<Reply?, Never>]())
    private let told = OSAllocatedUnfairLock(initialState: Set<Int>())

    /// - Parameter address: Nil in a build without our server: the app then finds everything itself.
    init(address: URL? = SyncClient.address?.appending(path: "poster"), session: URLSession = .uncached) {
        self.address = address
        self.session = session
    }

    /// Nil when the server can't be reached in time.
    func ask(_ id: Int, season: BackdropClient.Question.Season, crunchyroll: String?, _ placed: TMDBPlacement?) async -> Reply? {
        var items = ["anilist": "\(id)", "season": season.rawValue]
        items["tv"] = placed?.tvID.map(String.init)
        items["tvseason"] = placed?.season.map(String.init)
        items["shared"] = placed?.isShared == true ? "1" : nil
        // An older season never has Crunchyroll's.
        items["crunchyroll"] = season == .older ? nil : crunchyroll
        return await ask(items)
    }

    func ask(_ id: Int, film: Int) async -> Reply? {
        await ask(["anilist": "\(id)", "season": "only", "movie": "\(film)"])
    }

    private func ask(_ items: [String: String]) async -> Reply? {
        // In one order, as `running` goes by the address.
        guard let url = address?.appending(queryItems: items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }) else { return nil }
        let task = running.withLock { running in
            if let task = running[url] { return task }
            let task = Task.detached(priority: .userInitiated) { [session, self] () -> Reply? in
                defer { self.running.withLock { $0[url] = nil } }
                do {
                    let (data, response) = try await session.data(from: url)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let reply = try JSONDecoder().decode(Reply.self, from: data)
                    guard let picture = reply.url else { return reply }
                    return URL(string: picture)?.scheme == "https" ? reply : nil
                } catch {
                    Log.network.error("Tall picture from the server: \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }
            running[url] = task
            return task
        }
        return await withTimeLimit(BocchiConstants.TMDB.serverWait) { await task.value } ?? nil
    }

    /// - Parameter path: The poster at TMDB; nil when none is of this season.
    func tell(_ id: Int, _ placed: TMDBPlacement, _ path: String?) {
        guard let address, let tv = placed.tvID, told.withLock({ $0.insert(id).inserted }) else { return }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.httpBody = try? JSONEncoder().encode(Match(anilist: "\(id)", tv: "\(tv)", tvSeason: placed.season.map(String.init), path: path))
        Task { [session, request] in _ = try? await session.data(for: request) }
    }
}
