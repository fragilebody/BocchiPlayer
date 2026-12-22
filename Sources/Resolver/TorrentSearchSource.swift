//
//  TorrentSearchSource.swift
//  BocchiPlayer
//
//  Something that finds torrents for an episode. Two formats implement it: Shiru's torrent-source
//  extensions (`ShiruTorrentSource`) and Seanime's anime-torrent providers (`SeanimeTorrentSource`).
//  `SourceResolver` asks every enabled one the same way and merges what they find. Installing,
//  updating and settings stay with each format's own store.
//

import Foundation
import KitaCore

/// What a source is asked for one episode.
struct TorrentSearchRequest: Sendable {
    var media: ALMedia
    var episode: Int
    /// Shiru's query (titles, AniDB and TVDB ids and numbers), which Seanime's options are made from too.
    var query: TorrentQuery
    var preferences: SourcePreferences
    var isMovie: Bool
    /// The whole show is out, so batches are worth asking for.
    var wantsBatch: Bool

    init(media: ALMedia, episode: Int, zip: AniZipData?, preferences: SourcePreferences) {
        self.media = media
        self.episode = episode
        self.preferences = preferences
        query = TorrentQueryBuilder.query(media: media, episode: episode, zip: zip, resolution: preferences.resolution)
        isMovie = TorrentQueryBuilder.isMovie(media)
        wantsBatch = TorrentQueryBuilder.wantsBatch(media) && !isMovie
    }
}

/// How long torrent sources are given. AnimeTosho takes half a minute over a search nobody made lately, and
/// waiting is cheap: what other sources found is shown meanwhile (`SourceSearch`).
nonisolated enum TorrentSourceTimeout {
    static let request: TimeInterval = 45
    /// A whole search, which may be several requests.
    static let search: Duration = .seconds(100)
    /// No more lookups of missing hashes are started after this.
    static let hashLookups: Duration = .seconds(30)

    /// The limit for a request that asks for `asked` seconds. One willing to wait long gets longer; a short
    /// limit is there to try the next mirror, and stays.
    static func request(asking asked: TimeInterval) -> TimeInterval { asked >= 20 ? max(asked, request) : asked }
}

@MainActor
protocol TorrentSearchSource {
    /// What its results carry as `TorrentResult.sourceId`.
    var id: String { get }
    var name: String { get }
    /// Hands over what it finds through `found`, each part (the episode, batches) as soon as it has it.
    /// Parts it doesn't do are left out rather than thrown; it throws only when it failed outright.
    func search(_ request: TorrentSearchRequest, found: @escaping ([TorrentResult]) async -> Void) async throws
}

/// A Shiru torrent-source extension, run by `ExtensionRuntime`.
struct ShiruTorrentSource: TorrentSearchSource {
    let source: InstalledSource

    var id: String { source.id }
    var name: String { source.config.name }

    func search(_ request: TorrentSearchRequest, found: @escaping ([TorrentResult]) async -> Void) async throws {
        var kinds: [ExtensionRuntime.QueryKind] = [.single]
        if request.isMovie { kinds.append(.movie) }
        if request.wantsBatch { kinds.append(.batch) }
        // Every kind starts at once; awaited in turn (see `SourceSearch` on task groups).
        let tasks = kinds.map { kind in
            (kind, Task { @MainActor in
                let results = try await ExtensionRuntime.shared.query(source, kind: kind, request.query)
                await found(results)
                return !results.isEmpty
            })
        }
        var foundAny = false
        var failure: Error?
        for (kind, task) in tasks {
            do {
                if try await task.value { foundAny = true }
            } catch {
                // A source that only does single episodes says so for batches and movies; that's no failure.
                if kind != .single, ExtensionRuntime.describe(error).localizedCaseInsensitiveContains("does not implement") { continue }
                failure = failure ?? error
            }
        }
        if !foundAny, let failure { throw failure }
    }
}

/// Every enabled source of either format, for searching and naming results.
@MainActor
enum TorrentSources {
    /// In the user's order.
    static var enabled: [any TorrentSearchSource] {
        let sources: [any TorrentSearchSource] = ExtensionStore.shared.enabledSources.map(ShiruTorrentSource.init)
            + StreamProviderStore.shared.enabledTorrentProviders.map(SeanimeTorrentSource.init)
        return sorted(sources, by: BocchiSettings.shared.torrentSourceOrder) { $0.id }
    }

    /// `sources` in the user's order; those it doesn't name keep theirs, at the end.
    static func sorted<Source>(_ sources: [Source], by order: [String], id: (Source) -> String) -> [Source] {
        let named = order.compactMap { wanted in sources.first { id($0) == wanted } }
        return named + sources.filter { !order.contains(id($0)) }
    }

    /// The name of the source a result came from (also for one since disabled), else its id.
    static func name(of sourceId: String) -> String {
        if let provider = StreamProviderStore.shared.provider(SeanimeTorrentSource.providerID(from: sourceId) ?? "") {
            return provider.manifest.name
        }
        return ExtensionStore.shared.sources.first { $0.id == sourceId }?.config.name ?? sourceId
    }
}
