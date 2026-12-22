//
//  SeanimeRuntime.swift
//  BocchiPlayer
//
//  Runs Seanime online-streaming and anime-torrent providers in the hidden extension page `ExtensionRuntime` keeps.
//  The page is given Seanime's runtime once (crypto-js, Sucrase for TypeScript, and
//  `seanime-prelude.js`); each provider is then made from its saved code with bindings of its own.
//

import Foundation
import WebKit
import os
import KitaCore

nonisolated enum SeanimeError: LocalizedError {
    case noCode(String)
    case failed(String)
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .noCode(let name): return "\(name)'s code is missing. Remove the provider and add it again."
        case .failed(let why): return why
        case .timedOut(let what): return "\(what) took too long."
        }
    }
}

/// `search(opts)`'s argument, as Seanime makes it (hibike/onlinestream SearchOptions).
nonisolated struct StreamSearchOptions: Encodable, Sendable {
    struct Media: Encodable, Sendable {
        var id: Int
        var idMal: Int?
        var status: String
        var format: String
        var englishTitle: String?
        var romajiTitle: String
        var episodeCount: Int
        var synonyms: [String]
        var isAdult: Bool
        var startDate: FuzzyDate?
    }
    struct FuzzyDate: Encodable, Sendable {
        var year: Int
        var month: Int?
        var day: Int?
    }

    var media: Media
    var query: String
    var dub: Bool
    var year: Int

    init(media m: ALMedia, query: String, dub: Bool) {
        media = Media(id: m.id, idMal: m.idMal, status: m.status ?? "NOT_YET_RELEASED", format: m.format ?? "TV",
                      englishTitle: m.title.english, romajiTitle: m.title.romaji ?? m.title.userPreferred ?? query,
                      episodeCount: m.episodes ?? -1, synonyms: m.synonyms ?? [], isAdult: m.isAdult ?? false,
                      startDate: m.startDate?.year.map { FuzzyDate(year: $0, month: m.startDate?.month, day: m.startDate?.day) })
        self.query = query
        self.dub = dub
        year = m.startDate?.year ?? 0
    }
}

@MainActor
final class SeanimeRuntime {
    static let shared = SeanimeRuntime()

    static let searchTimeout: Duration = .seconds(60)
    static let callTimeout: Duration = .seconds(45)

    /// The page that was given the runtime scripts, and the task doing it.
    private weak var preparedPage: WKWebView?
    private var preparing: Task<WKWebView, Error>?
    /// Each provider made, with the JSON of its `getSettings()` answer (its shape depends on the kind).
    private var loaded: [String: Task<Data, Error>] = [:]
    /// How many calls each provider is answering. Its browsers live no longer than its calls.
    private var calls: [String: Int] = [:]
    /// The providers made so far that find torrents.
    private var torrentSources: Set<String> = []
    /// Setting values already given to the log scrubber.
    private var hiddenValues: Set<String> = []
    /// Where a provider's code comes from (tests give their own).
    var codeLoader: (InstalledStreamProvider) -> String? = { StreamProviderStore.shared.code(for: $0) }

    // MARK: - Loading

    /// The shared page, with Seanime's runtime in it.
    func page() async throws -> WKWebView {
        if let preparing, let view = try? await preparing.value, view === preparedPage { return view }
        let task = Task { @MainActor () throws -> WKWebView in
            let view = try await ExtensionRuntime.shared.page()
            for name in ["seanime-crypto-js", "seanime-sucrase", "seanime-prelude"] {
                guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
                      let source = try? String(contentsOf: url, encoding: .utf8) else {
                    throw SeanimeError.failed("BocchiPlayer is missing \(name).js.")
                }
                try await Self.evaluate(source + "\n;0", in: view)
            }
            ChromeDPHost.shared.eventPage = view
            self.preparedPage = view
            // Providers made in an earlier page are gone with it.
            self.loaded = [:]
            return view
        }
        preparing = task
        do {
            return try await task.value
        } catch {
            preparing = nil
            throw error
        }
    }

    /// The page's web process died, taking the runtime and every provider with it. The next call makes a new page.
    func pageClosed(_ view: WKWebView) {
        guard view === preparedPage || preparing != nil else { return }
        preparing = nil
        preparedPage = nil
        loaded = [:]
    }

    func isTorrentSource(_ id: String) -> Bool { torrentSources.contains(id) }

    /// Whether `id` is answering a call now.
    func isAnswering(_ id: String) -> Bool { calls[id] != nil }

    /// Hides what the user typed into a provider's settings (often an API key) from logs and the
    /// diagnostics export, which carry what providers print. Done as the values reach the provider, not
    /// as they are typed, and never undone in this run: earlier lines may still hold an old key.
    private func hideValues(of provider: InstalledStreamProvider) {
        for value in provider.secretValues where hiddenValues.insert(value).inserted { LogScrubber.register(value) }
    }

    private static func evaluate(_ script: String, in view: WKWebView) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            view.evaluateJavaScript(script, in: nil, in: .page) { result in
                switch result {
                case .success: continuation.resume()
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Makes an online-streaming provider (once) and answers its settings.
    @discardableResult
    func settings(for provider: InstalledStreamProvider) async throws -> StreamProviderSettings {
        let json = try await load(provider)
        return (try? JSONDecoder().decode(StreamProviderSettings.self, from: json)) ?? StreamProviderSettings(episodeServers: [], supportsDub: false)
    }

    /// Makes an anime-torrent provider (once) and answers its settings.
    @discardableResult
    func torrentSettings(for provider: InstalledStreamProvider) async throws -> TorrentProviderSettings {
        let json = try await load(provider)
        return (try? JSONDecoder().decode(TorrentProviderSettings.self, from: json)) ?? TorrentProviderSettings()
    }

    /// Makes the provider (once); answers the JSON of its `getSettings()`.
    private func load(_ provider: InstalledStreamProvider) async throws -> Data {
        let view = try await page()
        if let task = loaded[provider.id] { return try await task.value }
        if provider.isTorrentProvider { torrentSources.insert(provider.id) } else { torrentSources.remove(provider.id) }
        let task = Task { @MainActor () throws -> Data in
            guard let code = self.codeLoader(provider) else { throw SeanimeError.noCode(provider.manifest.name) }
            self.hideValues(of: provider)
            let values = provider.effectiveValues
            let filled = InstalledStreamProvider.substitutingPlaceholders(in: code, fields: provider.fields, values: values)
            let prefs = String(data: (try? JSONEncoder().encode(values)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
            Log.playback.notice("Loading Seanime provider \(provider.manifest.name, privacy: .public)")
            let answer = try await view.callAsyncJavaScript("return window.__seanime.load(id, code, ts, prefs)", arguments: [
                "id": provider.id, "code": filled, "ts": provider.manifest.isTypeScript, "prefs": prefs,
            ], in: nil, contentWorld: .page)
            return (answer as? String).flatMap { $0.data(using: .utf8) } ?? Data("null".utf8)
        }
        loaded[provider.id] = task
        do {
            let settings = try await task.value
            StreamProviderStore.shared.problems[provider.id] = nil
            return settings
        } catch {
            if loaded[provider.id] == task { loaded[provider.id] = nil }
            let message = ExtensionRuntime.describe(error)
            StreamProviderStore.shared.problems[provider.id] = message
            throw SeanimeError.failed(message)
        }
    }

    /// Forgets a provider; it is made again from its code (and settings) the next time it is asked.
    func unload(_ id: String) {
        loaded[id] = nil
        ChromeDPHost.shared.closeAll(of: id)
        StreamResolver.shared.forgetEpisodes(id)
        guard let view = preparedPage else { return }
        Task { _ = try? await view.callAsyncJavaScript("window.__seanime && window.__seanime.unload(id)", arguments: ["id": id],
                                                       in: nil, contentWorld: .page) }
    }

    // MARK: - Calls

    func search(_ provider: InstalledStreamProvider, _ options: StreamSearchOptions) async throws -> [StreamSearchResult] {
        let json = try await call(provider, "search", arguments: [Self.json(options)], timeout: Self.searchTimeout, what: "Searching \(provider.manifest.name)")
        return (try? JSONDecoder().decode([LossyElement<StreamSearchResult>].self, from: json))?.compactMap(\.value) ?? []
    }

    func findEpisodes(_ provider: InstalledStreamProvider, id: String) async throws -> [StreamEpisode] {
        let json = try await call(provider, "findEpisodes", arguments: [Self.json(id)], timeout: Self.callTimeout,
                                  what: "Listing \(provider.manifest.name)'s episodes")
        return (try? JSONDecoder().decode([LossyElement<StreamEpisode>].self, from: json))?.compactMap(\.value) ?? []
    }

    func findEpisodeServer(_ provider: InstalledStreamProvider, episode: StreamEpisode, server: String) async throws -> StreamEpisodeServer {
        let json = try await call(provider, "findEpisodeServer", arguments: [Self.json(episode), Self.json(server)], timeout: Self.callTimeout,
                                  what: "Getting \(server) from \(provider.manifest.name)")
        guard let answer = try? JSONDecoder().decode(StreamEpisodeServer.self, from: json) else {
            throw SeanimeError.failed("\(server) gave no video.")
        }
        return answer
    }

    // MARK: - Anime-torrent provider calls

    func torrentSmartSearch(_ provider: InstalledStreamProvider, _ options: TorrentSmartSearchOptions) async throws -> [AnimeTorrent] {
        let json = try await call(provider, "smartSearch", arguments: [Self.json(options)], timeout: TorrentSourceTimeout.search,
                                  what: "Searching \(provider.manifest.name)")
        return (try? JSONDecoder().decode([LossyElement<AnimeTorrent>].self, from: json))?.compactMap(\.value) ?? []
    }

    func torrentSearch(_ provider: InstalledStreamProvider, _ options: TorrentSimpleSearchOptions) async throws -> [AnimeTorrent] {
        let json = try await call(provider, "search", arguments: [Self.json(options)], timeout: TorrentSourceTimeout.search,
                                  what: "Searching \(provider.manifest.name)")
        return (try? JSONDecoder().decode([LossyElement<AnimeTorrent>].self, from: json))?.compactMap(\.value) ?? []
    }

    /// `getTorrentMagnetLink(torrent)`; empty when the provider has none.
    func torrentMagnetLink(_ provider: InstalledStreamProvider, _ torrent: AnimeTorrent) async throws -> String {
        let json = try await call(provider, "getTorrentMagnetLink", arguments: [Self.json(torrent)], timeout: Self.callTimeout,
                                  what: "Getting a magnet link from \(provider.manifest.name)")
        return (try? JSONDecoder().decode(String.self, from: json)) ?? ""
    }

    /// `getTorrentInfoHash(torrent)`; empty when the provider has none.
    func torrentInfoHash(_ provider: InstalledStreamProvider, _ torrent: AnimeTorrent) async throws -> String {
        let json = try await call(provider, "getTorrentInfoHash", arguments: [Self.json(torrent)], timeout: Self.callTimeout,
                                  what: "Getting an info hash from \(provider.manifest.name)")
        return (try? JSONDecoder().decode(String.self, from: json)) ?? ""
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        String(data: (try? JSONEncoder().encode(value)) ?? Data("null".utf8), encoding: .utf8) ?? "null"
    }

    /// Calls a provider method; answers the JSON of what it returned (`null` for nothing).
    private func call(_ provider: InstalledStreamProvider, _ method: String, arguments: [String], timeout: Duration, what: String) async throws -> Data {
        _ = try await load(provider)
        guard let view = preparedPage else { throw SeanimeError.failed("The extension page closed.") }
        let args = "[" + arguments.joined(separator: ",") + "]"
        let id = provider.id
        calls[id, default: 0] += 1
        defer {
            let left = (calls[id] ?? 1) - 1
            calls[id] = left > 0 ? left : nil
            // Settled, timed out or cancelled: a browser its code left open would keep others waiting.
            if left <= 0 { ChromeDPHost.shared.closeAll(of: id) }
        }
        // As in `ExtensionRuntime.query`: the call, the timeout and the caller's cancellation race,
        // because a cancelled task doesn't stop `callAsyncJavaScript`.
        let gate = FirstOutcome<String?>()
        let timer = Task {
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            gate.finish(.failure(SeanimeError.timedOut(what)))
        }
        defer { timer.cancel() }
        Task { @MainActor in
            do {
                let answer = try await view.callAsyncJavaScript("return await window.__seanime.call(id, method, args)",
                                                                arguments: ["id": id, "method": method, "args": args],
                                                                in: nil, contentWorld: .page)
                gate.finish(.success(answer as? String))
            } catch {
                gate.finish(.failure(error))
            }
        }
        let text = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { gate.wait($0) }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
        guard let text, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any] else {
            throw SeanimeError.failed("\(provider.manifest.name) gave an answer that could not be read.")
        }
        if let error = object["error"] as? String {
            Log.playback.error("\(provider.manifest.name, privacy: .public) \(method, privacy: .public): \(error, privacy: .public)")
            throw SeanimeError.failed(error)
        }
        let ok = object["ok"] ?? NSNull()
        return (try? JSONSerialization.data(withJSONObject: ok, options: [.fragmentsAllowed])) ?? Data("null".utf8)
    }
}
