//
//  StreamResolver.swift
//  BocchiPlayer
//
//  Plays an episode from the Seanime online-streaming providers: finds the anime on each provider
//  (romaji title, then English, as Seanime does), picks the episode, and tries the provider's servers
//  in order until one gives a stream that answers. Remembers each anime's match, and whether it was
//  last streamed or played from a torrent, in `stream-matches.json`.
//

import Foundation
import CryptoKit
import os
import KitaCore

nonisolated enum StreamResolverError: LocalizedError {
    case noProviders
    case nothing([String])

    var errorDescription: String? {
        switch self {
        case .noProviders:
            return "No streaming provider is turned on. Add one in Settings ▸ Sources, or play from torrents."
        case .nothing(let problems):
            let details = problems.isEmpty ? "" : "\n\n" + problems.joined(separator: "\n")
            return "No stream could be played. Try Choose Stream… or Choose Torrent… on the anime's page.\(details)"
        }
    }
}

/// How an anime was last played.
nonisolated enum EpisodeMode: Codable, Hashable, Sendable {
    case torrent
    /// `dub`: sub or dub as picked for this anime; nil follows Settings ▸ Sources ▸ Audio.
    case stream(provider: String, dub: Bool? = nil)
}

/// A stream ready to play: the provider, the server, the video and what it needs.
nonisolated struct StreamCandidate: Hashable, Sendable {
    var providerId: String
    var providerName: String
    var server: String
    var headers: [String: String]
    var video: StreamVideoSource
    var dub: Bool
    /// Font files for the subtitles: the server's and the video's.
    var fonts: [String] = []

    /// What the player is given. Subtitle files are fetched here with the provider's headers: they are
    /// often on another host that wants the same Referer, and the player sends a stream's headers to
    /// the stream's own host only.
    func playbackSource() async -> PlaybackSource {
        let subtitles = await StreamResolver.localSubtitles(video.subtitles, headers: headers)
        // The player fetches the fonts (with the stream's headers) and hands them to libass.
        var seen = Set<String>()
        let fontURLs = (fonts + video.fonts).filter { seen.insert($0).inserted }.compactMap(URL.init(string:))
        return PlaybackSource(url: URL(string: video.url) ?? URL(fileURLWithPath: "/"), httpHeaders: StreamResolver.requestHeaders(headers),
                              method: .directPlay, sourceId: "\(providerId):\(server)", externalSubtitles: StreamResolver.subtitles(subtitles),
                              fontURLs: fontURLs, isHLS: StreamMatcher.isHLS(video))
    }
}

@MainActor
final class StreamResolver {
    static let shared = StreamResolver()

    /// DEBUG `BOCCHI_FORCE_ONLINE`: this run streams by default without changing the saved setting.
    static var forceOnline = false
    /// DEBUG `BOCCHI_STREAM_PROVIDER`: only this provider is asked this run.
    static var onlyProvider: String?

    private let store: StreamProviderStore
    private let file: URL?
    private var state: Stored
    /// A stream picked on the anime's page for the next play of an episode.
    private var overrides: [String: StreamCandidate] = [:]
    /// What `findEpisodes` answered, for this run.
    private var episodeLists: [String: [StreamEpisode]] = [:]

    struct Match: Codable, Hashable, Sendable {
        var id: String
        var title: String
    }

    private struct Stored: Codable {
        var modes: [String: EpisodeMode] = [:]
        var matches: [String: Match] = [:]
    }

    init(store: StreamProviderStore? = nil, file: URL? = StreamResolver.defaultFile) {
        self.store = store ?? .shared
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            state = stored
        } else {
            state = Stored()
        }
    }

    nonisolated static var defaultFile: URL? {
        #if DEBUG
        if let folder = DebugLibrary.folder { return folder.appendingPathComponent("stream-matches.json") }
        #endif
        return StreamProviderStore.defaultFolder?.appendingPathComponent("stream-matches.json")
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: file, options: .atomic)
    }

    // MARK: - Modes and choices

    func mode(for mediaId: Int) -> EpisodeMode? { state.modes[String(mediaId)] }

    func setMode(_ mode: EpisodeMode?, for mediaId: Int) {
        state.modes[String(mediaId)] = mode
        save()
    }

    /// Whether Play streams this episode: a stream picked for it, the anime last streamed, or (for an
    /// anime with no choice yet) the "Play episodes from" setting.
    func wantsStream(mediaId: Int, episode: Int) -> Bool {
        if overrides["\(mediaId):\(episode)"] != nil { return true }
        switch mode(for: mediaId) {
        case .stream: return !store.enabledStreamingProviders.isEmpty
        case .torrent: return false
        case nil: return Self.forceOnline || BocchiSettings.shared.episodeSource == .online
        }
    }

    /// Whether a stream was just picked for the next play of `episode`.
    func hasPick(mediaId: Int, episode: Int) -> Bool { overrides["\(mediaId):\(episode)"] != nil }

    /// The next play of `episode` uses `candidate`, and the anime streams from its provider, subbed or
    /// dubbed as `candidate` is, after that.
    func override(_ candidate: StreamCandidate, mediaId: Int, episode: Int) {
        overrides["\(mediaId):\(episode)"] = candidate
        setMode(.stream(provider: candidate.providerId, dub: candidate.dub == Self.wantsDub ? nil : candidate.dub), for: mediaId)
    }

    /// Sub or dub, from Settings ▸ Sources ▸ Audio (Japanese audio is sub).
    static var wantsDub: Bool { BocchiSettings.shared.preferredAudio.lowercased() != "jpn" }

    /// Sub or dub for one anime: what was picked for it, else the setting.
    func wantsDub(mediaId: Int) -> Bool { pickedDub(mediaId) ?? Self.wantsDub }

    private func pickedDub(_ mediaId: Int) -> Bool? {
        if case .stream(_, let dub)? = mode(for: mediaId) { return dub }
        return nil
    }

    private static func matchKey(_ providerId: String, _ mediaId: Int, dub: Bool) -> String {
        "\(providerId)|\(mediaId)|\(dub ? "dub" : "sub")"
    }

    func savedMatch(provider: String, mediaId: Int, dub: Bool) -> Match? {
        state.matches[Self.matchKey(provider, mediaId, dub: dub)]
    }

    /// Uses `result` as the anime on `provider` from now on.
    func setMatch(_ result: StreamSearchResult, provider: String, mediaId: Int, dub: Bool) {
        state.matches[Self.matchKey(provider, mediaId, dub: dub)] = Match(id: result.id, title: result.title)
        save()
    }

    // MARK: - Steps

    /// The provider's search results for the anime (romaji, then English), deduplicated.
    func search(_ provider: InstalledStreamProvider, media: ALMedia, query: String? = nil, dub: Bool) async throws -> [StreamSearchResult] {
        var queries: [String]
        if let query, !query.isEmpty {
            queries = [query]
        } else {
            queries = [media.title.romaji, media.title.english].compactMap { $0 }.filter { !$0.isEmpty }
            if queries.isEmpty, let any = media.title.all.first { queries = [any] }
        }
        var seen = Set<String>()
        var results: [StreamSearchResult] = []
        var lastError: Error?
        for text in queries {
            do {
                let found = try await SeanimeRuntime.shared.search(provider, StreamSearchOptions(media: media, query: text, dub: dub))
                for result in found where seen.insert(result.id).inserted { results.append(result) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        if results.isEmpty, let lastError { throw lastError }
        return results
    }

    /// The anime on `provider`: the saved match, else the best search result (then saved). Nil when no
    /// result is close enough to be sure; the user can still pick one in Choose Stream.
    func match(_ provider: InstalledStreamProvider, media: ALMedia, dub: Bool) async throws -> Match? {
        if let saved = savedMatch(provider: provider.id, mediaId: media.id, dub: dub) { return saved }
        let results = try await search(provider, media: media, dub: dub)
        guard let best = StreamMatcher.confidentResult(results, titles: StreamMatcher.titles(of: media)) else {
            Log.playback.notice("\(provider.manifest.name, privacy: .public): none of \(results.count) results is close to \(media.id)")
            return nil
        }
        Log.playback.notice("\(provider.manifest.name, privacy: .public): matched \(media.id) to \(best.title, privacy: .public) (\(best.id, privacy: .public))")
        setMatch(best, provider: provider.id, mediaId: media.id, dub: dub)
        return Match(id: best.id, title: best.title)
    }

    func episodes(_ provider: InstalledStreamProvider, matchId: String) async throws -> [StreamEpisode] {
        let key = "\(provider.id)|\(matchId)"
        if let kept = episodeLists[key] { return kept }
        let list = try await SeanimeRuntime.shared.findEpisodes(provider, id: matchId)
        if !list.isEmpty { episodeLists[key] = list }
        return list
    }

    func forgetEpisodes(_ provider: String, matchId: String) { episodeLists["\(provider)|\(matchId)"] = nil }

    /// Drops every list `provider` gave: its code or settings changed, and ids can hold a mirror's address.
    func forgetEpisodes(_ provider: String) {
        episodeLists = episodeLists.filter { !$0.key.hasPrefix("\(provider)|") }
    }

    // MARK: - Playing

    /// For `AnimeServer`, which runs off the main actor.
    static func resolve(media: ALMedia, episode: Int, request: PlaybackRequest) async throws -> PlaybackSource {
        let attempt = BufferingStatus.Attempt(generation: request.generation)
        BufferingStatus.begin(attempt)
        return try await shared.playbackSource(for: media, episode: episode, attempt: attempt)
    }

    static func wantsStream(mediaId: Int, episode: Int) -> Bool {
        shared.wantsStream(mediaId: mediaId, episode: episode)
    }

    func playbackSource(for media: ALMedia, episode: Int, attempt: BufferingStatus.Attempt) async throws -> PlaybackSource {
        if let picked = overrides.removeValue(forKey: "\(media.id):\(episode)") {
            Log.playback.notice("Streaming \(media.id) episode \(episode) from the pick: \(picked.providerName, privacy: .public) \(picked.server, privacy: .public)")
            return await picked.playbackSource()
        }
        var providers = store.enabledStreamingProviders
        if let only = Self.onlyProvider { providers = store.streamingProviders.filter { $0.id == only } }
        guard !providers.isEmpty else { throw StreamResolverError.noProviders }
        // The provider the anime last streamed from goes first.
        if case .stream(let last, _)? = mode(for: media.id), let index = providers.firstIndex(where: { $0.id == last }) {
            providers.insert(providers.remove(at: index), at: 0)
        }
        let dub = wantsDub(mediaId: media.id)
        var problems: [String] = []
        for provider in providers {
            do {
                if let candidate = try await firstStream(provider, media: media, episode: episode, dub: dub, problems: &problems) {
                    PlaybackManager.shared.preparationMessage = nil
                    setMode(.stream(provider: provider.id, dub: pickedDub(media.id)), for: media.id)
                    return await candidate.playbackSource()
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problems.append("\(provider.manifest.name): \(ExtensionRuntime.describe(error))")
            }
            // The user may play something else by now, with a log of its own.
            if attempt.isCurrent {
                PlayerEventLog.shared.add(.warning, "\(provider.manifest.name) had no stream that works.", detail: problems.last)
            }
        }
        PlaybackManager.shared.preparationMessage = nil
        Log.playback.error("No stream for \(media.id) episode \(episode): \(problems.joined(separator: "; "), privacy: .public)")
        throw StreamResolverError.nothing(problems)
    }

    /// The first of the provider's servers whose stream answers.
    private func firstStream(_ provider: InstalledStreamProvider, media: ALMedia, episode: Int, dub: Bool,
                             problems: inout [String]) async throws -> StreamCandidate? {
        let name = provider.manifest.name
        let settings = try await SeanimeRuntime.shared.settings(for: provider)
        if dub && !settings.supportsDub {
            problems.append("\(name): has no dubs")
            return nil
        }
        PlaybackManager.shared.preparationMessage = "Searching \(name)…"
        guard let match = try await match(provider, media: media, dub: dub) else {
            problems.append("\(name): the anime was not found (Choose Stream ▸ Change Match lists what was)")
            return nil
        }
        PlaybackManager.shared.preparationMessage = "Finding episode \(episode) on \(name)…"
        var isKept = episodeLists["\(provider.id)|\(match.id)"] != nil
        var list = try await episodes(provider, matchId: match.id)
        var found = StreamMatcher.episode(episode, in: list, isMovie: media.isMovie)
        if found == nil {
            // A list kept from earlier in the run may predate the episode.
            forgetEpisodes(provider.id, matchId: match.id)
            isKept = false
            list = try await episodes(provider, matchId: match.id)
            found = StreamMatcher.episode(episode, in: list, isMovie: media.isMovie)
        }
        guard let entry = found else {
            problems.append("\(name): no episode \(episode) in \(match.title) (\(list.count) listed)")
            return nil
        }
        let servers = settings.episodeServers.isEmpty ? ["default"] : settings.episodeServers
        if let stream = try await firstServer(servers, of: provider, entry: entry, media: media, episode: episode, dub: dub, problems: &problems) {
            return stream
        }
        // The kept list's ids or addresses may have gone stale since: once more with a new one.
        guard isKept else { return nil }
        forgetEpisodes(provider.id, matchId: match.id)
        list = try await episodes(provider, matchId: match.id)
        guard let fresh = StreamMatcher.episode(episode, in: list, isMovie: media.isMovie), fresh != entry else { return nil }
        return try await firstServer(servers, of: provider, entry: fresh, media: media, episode: episode, dub: dub, problems: &problems)
    }

    private func firstServer(_ servers: [String], of provider: InstalledStreamProvider, entry: StreamEpisode, media: ALMedia, episode: Int,
                             dub: Bool, problems: inout [String]) async throws -> StreamCandidate? {
        let name = provider.manifest.name
        for server in servers {
            try Task.checkCancellation()
            PlaybackManager.shared.preparationMessage = "Getting \(server) from \(name)…"
            do {
                let answer = try await SeanimeRuntime.shared.findEpisodeServer(provider, episode: entry, server: server)
                guard let video = StreamMatcher.video(answer.videoSources, preferred: BocchiSettings.shared.preferredResolution) else {
                    problems.append("\(name) \(server): no video")
                    continue
                }
                if let why = await Self.check(video, headers: answer.headers) {
                    problems.append("\(name) \(server): \(why)")
                    continue
                }
                Log.playback.notice("Streaming \(media.id) episode \(episode) from \(name, privacy: .public) \(server, privacy: .public) \(video.quality, privacy: .public): \(video.url, privacy: .private)")
                #if DEBUG
                for subtitle in video.subtitles {
                    Log.playback.debug("Stream subtitle \(subtitle.language, privacy: .public): \(subtitle.url, privacy: .public)")
                }
                Log.playback.debug("Stream headers: \(answer.headers.description, privacy: .public)")
                #endif
                return StreamCandidate(providerId: provider.id, providerName: name, server: answer.server.isEmpty ? server : answer.server,
                                       headers: answer.headers, video: video, dub: dub, fonts: answer.fonts)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problems.append("\(name) \(server): \(ExtensionRuntime.describe(error))")
            }
        }
        return nil
    }

    // MARK: - Checking and converting

    nonisolated private static let checkSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    /// Why a stream won't play, or nil when it answers: an HLS playlist must begin `#EXTM3U`, and a
    /// file must answer a ranged request. Only the start is read: a host that ignores the range sends
    /// the whole file.
    nonisolated static func check(_ video: StreamVideoSource, headers: [String: String]) async -> String? {
        guard let url = URL(string: video.url), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "the video address is not a web address"
        }
        var request = URLRequest(url: url)
        for (key, value) in requestHeaders(headers) { request.setValue(value, forHTTPHeaderField: key) }
        let hls = StreamMatcher.isHLS(video)
        if !hls { request.setValue("bytes=0-1023", forHTTPHeaderField: "Range") }
        do {
            let (bytes, response) = try await checkSession.bytes(for: request)
            defer { bytes.task.cancel() }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { return "the stream answered \(status)" }
            if hls {
                var data = Data()
                for try await byte in bytes {
                    data.append(byte)
                    if data.count == 64 { break }
                }
                let head = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
                guard head.hasPrefix("#EXTM3U") else { return "the playlist is not HLS" }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The subtitles with each file downloaded (with `headers`) to a temporary file; one that can't be
    /// downloaded keeps its address.
    @concurrent nonisolated static func localSubtitles(_ list: [StreamSubtitle], headers: [String: String]) async -> [StreamSubtitle] {
        guard !list.isEmpty else { return list }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BocchiStreamSubtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sendHeaders = requestHeaders(headers)
        return await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, subtitle) in list.enumerated() {
                group.addTask {
                    guard let url = URL(string: subtitle.url), url.scheme?.hasPrefix("http") == true else { return (index, nil) }
                    var request = URLRequest(url: url, timeoutInterval: 15)
                    for (key, value) in sendHeaders { request.setValue(value, forHTTPHeaderField: key) }
                    guard let (data, response) = try? await checkSession.data(for: request),
                          (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false, !data.isEmpty else {
                        return (index, nil)
                    }
                    // Some hosts disguise the files (".jpeg"); the contents say what they are.
                    let ext = subtitleFormat(of: data) ?? (url.pathExtension.isEmpty ? "vtt" : url.pathExtension.lowercased())
                    // Named by address, so playing the episode again replaces rather than adds.
                    let name = SHA256.hash(data: Data(subtitle.url.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
                    let file = folder.appendingPathComponent("\(name).\(ext)")
                    guard (try? data.write(to: file, options: .atomic)) != nil else { return (index, nil) }
                    return (index, file)
                }
            }
            var out = list
            for await (index, file) in group {
                if let file { out[index].url = file.absoluteString }
            }
            return out
        }
    }

    /// "vtt", "ass" or "srt" from a subtitle file's first bytes, or nil.
    nonisolated static func subtitleFormat(of data: Data) -> String? {
        let head = String(decoding: data.prefix(512), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if head.hasPrefix("WEBVTT") { return "vtt" }
        if head.hasPrefix("[Script Info]") { return "ass" }
        if head.first?.isNumber == true, head.contains("-->") { return "srt" }
        return nil
    }

    /// The provider's headers, plus a Safari user agent when it gives none.
    nonisolated static func requestHeaders(_ headers: [String: String]) -> [String: String] {
        var out = headers.filter { !$0.value.isEmpty }
        if !out.keys.contains(where: { $0.lowercased() == "user-agent" }) { out["User-Agent"] = SeanimeFetch.safariUserAgent }
        return out
    }

    nonisolated static func subtitles(_ list: [StreamSubtitle]) -> [ExternalSubtitle] {
        list.enumerated().compactMap { index, subtitle in
            guard let url = URL(string: subtitle.url), url.isFileURL || url.scheme?.hasPrefix("http") == true else { return nil }
            let hint = url.pathExtension.lowercased()
            return ExternalSubtitle(url: url, title: subtitle.language.isEmpty ? "Subtitles \(index + 1)" : subtitle.language,
                                    language: languageCode(subtitle.language), streamIndex: 1000 + index, isDefault: subtitle.isDefault,
                                    formatHint: ["vtt", "srt", "ass", "ssa"].contains(hint) ? hint : nil)
        }
    }

    /// "English", "en", "Portuguese (Brazil)" → an ISO 639-2 code ("eng", "por").
    nonisolated static func languageCode(_ label: String) -> String? {
        let text = label.lowercased().trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let base = text.split(whereSeparator: { $0 == "(" || $0 == "-" || $0 == "_" || $0 == " " }).first.map(String.init) ?? text
        if base.count <= 3, let code = Locale.LanguageCode(base).identifier(.alpha3) { return code }
        let english = Locale(identifier: "en")
        for identifier in Locale.LanguageCode.isoLanguageCodes {
            if english.localizedString(forLanguageCode: identifier.identifier)?.lowercased() == base {
                return identifier.identifier(.alpha3) ?? identifier.identifier
            }
        }
        return nil
    }
}
