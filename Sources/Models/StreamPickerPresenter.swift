//
//  StreamPickerPresenter.swift
//  BocchiPlayer
//
//  Which episode the stream picker is open for, and what each streaming provider has for it.
//

import Foundation
import Combine
import KitaCore

@MainActor
final class StreamPickerPresenter: ObservableObject {
    static let shared = StreamPickerPresenter()

    struct Request: Identifiable {
        let id = UUID()
        let media: ALMedia
        let episode: Int
    }

    @Published var request: Request?

    func choose(media: ALMedia, episode: Int) {
        request = Request(media: media, episode: episode)
    }

    /// Plays `candidate` for the episode; the anime streams from its provider from now on.
    func play(_ candidate: StreamCandidate, media: ALMedia, episode: Int) {
        request = nil
        StreamResolver.shared.override(candidate, mediaId: media.id, episode: episode)
        Task { await TorrentPickerPresenter.startEpisode(media: media, episode: episode) }
    }
}

/// One provider's findings for the sheet.
@MainActor
final class StreamProviderModel: ObservableObject, Identifiable {
    enum ServerState {
        case waiting
        case loading
        case ready(StreamEpisodeServer)
        case failed(String)
    }

    let provider: InstalledStreamProvider
    let media: ALMedia
    let episode: Int
    nonisolated var id: String { provider.manifest.id }

    @Published var dub: Bool
    @Published var status: String?
    @Published var problem: String?
    @Published var match: StreamResolver.Match?
    @Published var results: [StreamSearchResult] = []
    @Published var servers: [(name: String, state: ServerState)] = []
    @Published var supportsDub = true
    private var work: Task<Void, Never>?

    init(provider: InstalledStreamProvider, media: ALMedia, episode: Int, dub: Bool) {
        self.provider = provider
        self.media = media
        self.episode = episode
        self.dub = dub
    }

    func start() {
        work?.cancel()
        work = Task { await run() }
    }

    func stop() { work?.cancel() }

    /// Uses another of the search results as the anime, and looks again.
    func use(_ result: StreamSearchResult) {
        StreamResolver.shared.setMatch(result, provider: provider.id, mediaId: media.id, dub: dub)
        start()
    }

    /// Searches the provider for `text` instead of the anime's titles.
    func search(_ text: String) {
        work?.cancel()
        work = Task {
            status = "Searching for “\(text)”…"
            problem = nil
            do {
                results = try await StreamResolver.shared.search(provider, media: media, query: text, dub: dub)
                status = nil
                if results.isEmpty { problem = "Nothing found for “\(text)”." }
            } catch {
                status = nil
                problem = ExtensionRuntime.describe(error)
            }
        }
    }

    private func run() async {
        let resolver = StreamResolver.shared
        problem = nil
        servers = []
        match = nil
        do {
            status = "Loading…"
            let settings = try await SeanimeRuntime.shared.settings(for: provider)
            supportsDub = settings.supportsDub
            if dub && !settings.supportsDub {
                status = nil
                problem = "This provider has no dubs."
                return
            }
            status = "Searching…"
            if results.isEmpty {
                results = (try? await resolver.search(provider, media: media, dub: dub)) ?? []
            }
            guard let found = try await resolver.match(provider, media: media, dub: dub) else {
                status = nil
                problem = results.isEmpty ? "The anime was not found." : "No result is clearly this anime. Pick it under Change Match."
                return
            }
            match = found
            status = "Finding episode \(episode)…"
            let list = try await resolver.episodes(provider, matchId: found.id)
            guard let entry = StreamMatcher.episode(episode, in: list, isMovie: media.isMovie) else {
                status = nil
                problem = "No episode \(episode) (\(list.count) listed)."
                return
            }
            let names = settings.episodeServers.isEmpty ? ["default"] : settings.episodeServers
            servers = names.map { ($0, .waiting) }
            status = nil
            for (index, name) in names.enumerated() {
                try Task.checkCancellation()
                servers[index].state = .loading
                do {
                    let answer = try await SeanimeRuntime.shared.findEpisodeServer(provider, episode: entry, server: name)
                    servers[index].state = answer.videoSources.isEmpty ? .failed("No video") : .ready(answer)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    servers[index].state = .failed(ExtensionRuntime.describe(error))
                }
            }
            // Nothing worked: the kept list may be stale, so opening this again asks for a new one.
            let isAnyReady = servers.contains { if case .ready = $0.state { return true } else { return false } }
            if !isAnyReady { resolver.forgetEpisodes(provider.id, matchId: found.id) }
        } catch is CancellationError {
        } catch {
            status = nil
            problem = ExtensionRuntime.describe(error)
        }
    }
}
