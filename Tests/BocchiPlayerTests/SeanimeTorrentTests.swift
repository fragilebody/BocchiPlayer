//
//  SeanimeTorrentTests.swift
//  BocchiPlayerTests
//
//  Seanime anime-torrent providers: which manifests are taken, how a provider is asked, how its
//  answers become torrent results, and the `TorrentSearchSource` list `SourceResolver` asks.
//

import Foundation
import KitaCore
import Testing
@testable import BocchiPlayer

@MainActor
@Suite(.serialized) struct SeanimeTorrentTests {
    static let hashA = "0123456789abcdef0123456789abcdef01234567"
    static let hashB = "89abcdef0123456789abcdef0123456789abcdef"

    static func manifest(id: String, type: String, payload: String = "class Provider {}") -> String {
        #"{ "id": "\#(id)", "name": "\#(id) name", "version": "1.0.0", "type": "\#(type)", "language": "javascript", "payload": \#(String(data: try! JSONEncoder().encode(payload), encoding: .utf8)!) }"#
    }

    static func manifests(_ json: String) throws -> [SeanimeManifest] {
        try #require(StreamProviderStore.manifests(in: Data(json.utf8)))
    }

    // MARK: - Which manifests are taken

    @Test func onlyStreamingAndTorrentProvidersAreTaken() throws {
        let mixed = try Self.manifests("[" + [
            Self.manifest(id: "tosho", type: "anime-torrent-provider"),
            Self.manifest(id: "stream", type: "onlinestream-provider"),
            Self.manifest(id: "manga", type: "manga-provider"),
            Self.manifest(id: "plug", type: "plugin"),
        ].joined(separator: ",") + "]")
        #expect(try StreamProviderStore.supported(mixed).map(\.id) == ["tosho", "stream"])

        let manga = try Self.manifests(Self.manifest(id: "manga", type: "manga-provider"))
        #expect(throws: StreamProviderError.wrongType("manga name", "manga-provider")) { try StreamProviderStore.supported(manga) }
        let message = StreamProviderError.wrongType("manga name", "manga-provider").errorDescription ?? ""
        #expect(message.contains("online-streaming and anime-torrent providers"))
        let custom = try Self.manifests(Self.manifest(id: "custom", type: "custom-source"))
        #expect(throws: StreamProviderError.self) { try StreamProviderStore.supported(custom) }
    }

    /// Each kind is saved to its own file, so an older build never takes a torrent provider for a stream.
    @Test func eachKindIsSavedToItsOwnFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("seanime-torrent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = folder.appendingPathComponent("list.json")
        try Data(("[" + Self.manifest(id: "tosho", type: "anime-torrent-provider") + "," + Self.manifest(id: "stream", type: "onlinestream-provider")
                  + "," + Self.manifest(id: "manga", type: "manga-provider") + "]").utf8).write(to: list)

        let store = StreamProviderStore(folder: folder)
        #expect(try await store.add(list.path) == 2)
        #expect(store.torrentProviders.map(\.id) == ["tosho"])
        #expect(store.streamingProviders.map(\.id) == ["stream"])
        #expect(store.enabledStreamingProviders.map(\.id) == ["stream"])

        let streams = try JSONDecoder().decode([InstalledStreamProvider].self, from: Data(contentsOf: folder.appendingPathComponent("stream-providers.json")))
        let torrents = try JSONDecoder().decode([InstalledStreamProvider].self, from: Data(contentsOf: folder.appendingPathComponent("torrent-providers.json")))
        #expect(streams.map(\.id) == ["stream"])
        #expect(torrents.map(\.id) == ["tosho"])

        let reread = StreamProviderStore(folder: folder)
        #expect(Set(reread.providers.map(\.id)) == ["tosho", "stream"])
        try Data(("[" + Self.manifest(id: "second", type: "onlinestream-provider") + "]").utf8).write(to: list)
        try await reread.add(list.path)
        reread.moveStreamingProviders(from: [1], to: 0)
        #expect(StreamProviderStore(folder: folder).streamingProviders.map(\.id) == ["second", "stream"])
        #expect(reread.torrentProviders.map(\.id) == ["tosho"])
        #expect(reread.code(for: try #require(reread.provider("tosho"))) == "class Provider {}")

        reread.remove("tosho")
        let emptied = try JSONDecoder().decode([InstalledStreamProvider].self, from: Data(contentsOf: folder.appendingPathComponent("torrent-providers.json")))
        #expect(emptied.isEmpty)
    }

    // MARK: - Answers

    @Test func torrentsDecodeLeniently() throws {
        let json = #"""
        [{ "name": "[Group] Show - 03 [1080p].mkv", "date": "2024-05-01T12:00:00Z", "size": "1500000000", "seeders": 12,
           "leechers": "3", "downloadCount": 40, "link": "https://tosho.test/view/1", "infoHash": "\#(Self.hashA.uppercased())",
           "episodeNumber": "3", "isBatch": false, "confirmed": true, "extra": 1 },
         { "name": "No numbers" },
         7]
        """#
        let torrents = try JSONDecoder().decode([LossyElement<AnimeTorrent>].self, from: Data(json.utf8)).compactMap(\.value)
        #expect(torrents.count == 2)
        let first = try #require(torrents.first)
        #expect(first.size == 1_500_000_000 && first.leechers == 3 && first.episodeNumber == 3)
        #expect(first.infoHash == Self.hashA)
        #expect(first.confirmed)
        #expect(torrents[1].episodeNumber == -1 && torrents[1].seeders == 0)

        // Handed back to the provider as it came, extra fields included.
        let echoed = String(data: try JSONEncoder().encode(first), encoding: .utf8) ?? ""
        #expect(echoed.contains(#""extra":1"#))
    }

    @Test func settingsDecodeWithDefaults() throws {
        let full = try JSONDecoder().decode(TorrentProviderSettings.self, from: Data(#"{"canSmartSearch":true,"smartSearchFilters":["batch","resolution"],"type":"special"}"#.utf8))
        #expect(full.supports("batch") && full.supports("resolution") && !full.supports("episodeNumber"))
        #expect(full.type == "special")
        let none = try JSONDecoder().decode(TorrentProviderSettings.self, from: Data("{}".utf8))
        #expect(!none.canSmartSearch && none.type == "main")
        // Filters only count for a provider that smart searches.
        #expect(!TorrentProviderSettings(canSmartSearch: false, smartSearchFilters: ["batch"]).supports("batch"))
    }

    // MARK: - Asking

    /// Bocchi's AniList entry, with an AniZip answer numbering it from an earlier season (absolute 15
    /// for episode 3) and AniDB ids.
    static func request(episode: Int = 3, format: String = "TV", status: String = "FINISHED", resolution: String = "1080") throws -> TorrentSearchRequest {
        let media = try JSONDecoder().decode(ALMedia.self, from: Data(#"{"id":130003,"idMal":47917,"title":{"romaji":"Bocchi the Rock! (Season 2)","english":"BOCCHI THE ROCK!"},"format":"\#(format)","status":"\#(status)","episodes":12,"synonyms":["Botchi"],"startDate":{"year":2022,"month":10,"day":9}}"#.utf8))
        let zip = try JSONDecoder().decode(AniZipData.self, from: Data(#"""
        {"episodeCount":12,"specialCount":0,"mappings":{"anidb_id":777},
         "episodes":{"3":{"episode":"3","episodeNumber":3,"absoluteEpisodeNumber":15,"anidbEid":999}}}
        """#.utf8))
        return TorrentSearchRequest(media: media, episode: episode, zip: zip,
                                    preferences: SourcePreferences(resolution: resolution, audioLanguage: "jpn", releaseGroups: [], autoSelect: true))
    }

    @Test func smartSearchFillsOnlyTheListedFilters() throws {
        let request = try Self.request()
        let all = TorrentProviderSettings(canSmartSearch: true, smartSearchFilters: ["batch", "episodeNumber", "resolution", "query", "bestReleases"])
        let searches = SeanimeTorrentSearch.smartSearches(request, settings: all)
        #expect(searches.count == 2) // the episode, and a batch: the show is out
        let single = try #require(searches.first)
        #expect(single.episodeNumber == 3 && single.resolution == "1080" && !single.batch)
        #expect(single.anidbAID == 777 && single.anidbEID == 999)
        #expect(single.media.absoluteSeasonOffset == 12)
        #expect(single.media.romajiTitle == "Bocchi the Rock! (Season 2)" && single.media.synonyms == ["Botchi"])
        #expect(single.query.isEmpty)
        #expect(searches[1].batch && searches[1].episodeNumber == 0)

        let bare = SeanimeTorrentSearch.smartSearches(request, settings: TorrentProviderSettings(canSmartSearch: true))
        #expect(bare.count == 1)
        #expect(bare[0].episodeNumber == 0 && bare[0].resolution.isEmpty && !bare[0].batch)
        // The AniDB ids go to every provider, as Seanime sends them.
        #expect(bare[0].anidbEID == 999)
    }

    @Test func noBatchWhileAiringAndMoviesAskForEpisodeOne() throws {
        let all = TorrentProviderSettings(canSmartSearch: true, smartSearchFilters: ["batch", "episodeNumber", "resolution"])
        let airing = try Self.request(status: "RELEASING")
        #expect(SeanimeTorrentSearch.smartSearches(airing, settings: all).count == 1)
        let movie = try Self.request(episode: 1, format: "MOVIE")
        let searches = SeanimeTorrentSearch.smartSearches(movie, settings: all)
        #expect(searches.count == 1 && searches[0].episodeNumber == 1)
        let any = try Self.request(resolution: "")
        #expect(SeanimeTorrentSearch.smartSearches(any, settings: all)[0].resolution.isEmpty)
    }

    @Test func plainSearchUsesTheCleanedTitle() throws {
        let options = SeanimeTorrentSearch.simpleSearch(try Self.request())
        #expect(options.query == "Bocchi the Rock")
        #expect(SeanimeTorrentSearch.cleanTitle("Mushoku Tensei: Jobless Reincarnation Season 2 Part 2") == "Mushoku Tensei Jobless Reincarnation")
        #expect(SeanimeTorrentSearch.cleanTitle("Kusuriya no Hitorigoto 2nd Season") == "Kusuriya no Hitorigoto")
    }

    // MARK: - Reading answers

    @Test func otherEpisodesAreDropped() throws {
        let request = try Self.request()
        func keeps(_ torrent: AnimeTorrent) -> Bool { SeanimeTorrentSearch.matches(torrent, request) }
        #expect(keeps(AnimeTorrent(name: "anything", episodeNumber: 3, confirmed: true)))
        #expect(keeps(AnimeTorrent(name: "anything", episodeNumber: 15)))      // absolute numbering
        #expect(!keeps(AnimeTorrent(name: "[G] Show - 03", episodeNumber: 4)))  // the provider's number wins
        #expect(keeps(AnimeTorrent(name: "[SubsPlease] Bocchi the Rock! S2 - 03 (1080p) [ABCD1234].mkv")))
        #expect(!keeps(AnimeTorrent(name: "[SubsPlease] Bocchi the Rock! - 04 (1080p) [ABCD1234].mkv")))
        #expect(keeps(AnimeTorrent(name: "[Group] Bocchi the Rock! S2 - 15 [1080p]")))
        #expect(keeps(AnimeTorrent(name: "[Group] Bocchi the Rock! (01-12) [1080p]")))  // a range: a batch
        #expect(keeps(AnimeTorrent(name: "Bocchi the Rock! complete", isBatch: true)))
        #expect(keeps(AnimeTorrent(name: "[G] Show - 07", episodeNumber: -1, confirmed: false) ) == false)
        let movie = try Self.request(episode: 1, format: "MOVIE")
        #expect(SeanimeTorrentSearch.matches(AnimeTorrent(name: "[G] Film - 02"), movie))
    }

    /// A plain search lists every season; the request is for season 2's episode 3 (absolute 15).
    @Test func otherSeasonsAreDropped() throws {
        let request = try Self.request()
        func keeps(_ name: String, _ number: Int = -1) -> Bool {
            SeanimeTorrentSearch.matches(AnimeTorrent(name: name, episodeNumber: number), request)
        }
        #expect(!keeps("[Group] Bocchi the Rock! - 03 [1080p].mkv")) // no season: the first one's
        #expect(!keeps("[Group] Bocchi the Rock! - 03 [1080p].mkv", 3))
        #expect(!keeps("Bocchi the Rock! S01E03 1080p WEB-DL"))
        #expect(!keeps("Bocchi the Rock! S03E03 1080p WEB-DL"))
        #expect(!keeps("Bocchi the Rock! S03E15 1080p WEB-DL"))
        #expect(keeps("Bocchi the Rock! S02E03 1080p WEB-DL"))
        #expect(keeps("[Group] Bocchi the Rock! 2nd Season - 03 [1080p].mkv"))
        #expect(keeps("[Group] Bocchi the Rock! - 15 [1080p].mkv"))
        #expect(keeps("Bocchi the Rock! S01E15 1080p WEB-DL")) // numbered on from season 1
        // An anime whose titles name no season takes releases that name none.
        var first = request
        first.media.title = try JSONDecoder().decode(ALMedia.self, from: Data(#"{"id":1,"title":{"romaji":"Bocchi the Rock!"}}"#.utf8)).title
        #expect(SeanimeTorrentSearch.matches(AnimeTorrent(name: "[Group] Bocchi the Rock! - 03 [1080p].mkv"), first))
    }

    @Test func titlesNameTheirSeason() {
        let named: [(String, Int?)] = [("Show Season 2", 2), ("Show 3rd Season Part 2", 3), ("Show Second Season", 2), ("Show S2", 2),
                                       ("Mob Psycho 100 II", 2), ("Show 2", 2), ("Bocchi the Rock!", nil), ("Mob Psycho 100", nil), ("Show 86", nil)]
        for (title, season) in named { #expect(SeanimeTorrentSearch.seasonNamed(in: title) == season, "\(title)") }
    }

    /// 12.5 is a recap: never episode 12, nor a batch.
    @Test func episodesInBetweenAreDropped() throws {
        let request = try Self.request()
        let given = try JSONDecoder().decode(AnimeTorrent.self, from: Data(#"{"name":"Recap","episodeNumber":3.5}"#.utf8))
        #expect(given.episodeNumber == -1 && given.isBetweenEpisodes)
        #expect(!SeanimeTorrentSearch.matches(given, request))
        #expect(!SeanimeTorrentSearch.matches(AnimeTorrent(name: "[Group] Bocchi the Rock! S2 - 03.5 [1080p].mkv"), request))
    }

    @Test func numbersNoIntHoldsDoNotCrash() throws {
        let json = #"{"name":"x","seeders":"NaN","leechers":"inf","downloadCount":1e20,"size":"-1e300","episodeNumber":"nan","link":1e20}"#
        let torrent = try JSONDecoder().decode(AnimeTorrent.self, from: Data(json.utf8))
        #expect(torrent.seeders == 0 && torrent.leechers == 0 && torrent.downloadCount == 0 && torrent.size == 0)
        #expect(torrent.episodeNumber == -1 && !torrent.isBetweenEpisodes)
        #expect(torrent.link == "1e+20")
        #expect(try JSONDecoder().decode(StreamEpisode.self, from: Data(#"{"id":1e300,"number":"inf"}"#.utf8)).number == -1)
        #expect(try JSONDecoder().decode(SeanimeConfigField.self, from: Data(#"{"type":"text","name":"a","default":1e20}"#.utf8)).default == "1e+20")
        #expect(try JSONDecoder().decode(AnimeTorrent.self, from: Data(#"{"name":"x","seeders":12.9}"#.utf8)).seeders == 12)
    }

    // MARK: - The store

    static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("seanime-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// One download failing adds nothing, rather than providers that are gone after a restart.
    @Test func aListIsAddedWholeOrNotAtAll() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = folder.appendingPathComponent("list.json")
        try Data(("[" + Self.manifest(id: "one", type: "onlinestream-provider")
                  + #",{ "id": "two", "name": "Two", "version": "1.0.0", "type": "onlinestream-provider", "payloadURI": "missing.js" }]"#).utf8).write(to: list)
        let store = StreamProviderStore(folder: folder)
        await #expect(throws: StreamProviderError.self) { try await store.add(list.path) }
        #expect(store.providers.isEmpty)
        #expect(StreamProviderStore(folder: folder).providers.isEmpty)
    }

    @Test func aProviderRemovedDuringAnUpdateStaysRemoved() async throws {
        let page = try LoopbackPage()
        let port = try await page.start()
        defer { page.stop() }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Installed as 1.0.0; the server has 2.0.0 and answers after half a second.
        let installed = InstalledStreamProvider(manifest: try #require(try Self.manifests(Self.manifest(id: "slow", type: "onlinestream-provider")).first),
                                                manifestURL: "http://127.0.0.1:\(port)/slow-manifest", enabled: true, values: [:])
        let file = folder.appendingPathComponent("stream-providers.json")
        try JSONEncoder().encode([installed]).write(to: file)
        let updating = StreamProviderStore(folder: folder)
        #expect(await updating.checkForUpdates() == ["slow name"])
        #expect(updating.provider("slow")?.manifest.version == "2.0.0")

        try JSONEncoder().encode([installed]).write(to: file)
        let removing = StreamProviderStore(folder: folder)
        let check = Task { await removing.checkForUpdates() }
        try await Task.sleep(for: .milliseconds(100))
        removing.remove("slow")
        #expect(await check.value.isEmpty)
        #expect(removing.providers.isEmpty)
    }

    @Test func torrentsBecomeResults() throws {
        let request = try Self.request()
        let magnet = "magnet:?xt=urn:btih:\(Self.hashB)&dn=x"
        let confirmed = SeanimeTorrentSearch.result(
            AnimeTorrent(name: "[SubsPlease] Bocchi - 03 (1080p)", date: "2024-05-01T12:00:00Z", size: 1_400_000_000, seeders: 50,
                         leechers: 2, downloadCount: 900, link: "https://tosho.test/view/1", magnetLink: magnet,
                         episodeNumber: 3, isBestRelease: true, confirmed: true),
            sourceId: "seanime:tosho", request: request)
        #expect(confirmed.link == magnet)
        #expect(confirmed.hash == Self.hashB)
        #expect(confirmed.downloads == 900 && confirmed.size == 1_400_000_000)
        #expect(confirmed.date == ISO8601DateFormatter.flexible("2024-05-01T12:00:00Z"))
        #expect(confirmed.accuracy == "high")
        #expect(confirmed.type == "best")
        #expect(confirmed.sourceId == "seanime:tosho")

        let pageOnly = SeanimeTorrentSearch.result(
            AnimeTorrent(name: "[G] Bocchi (01-12) [1080p]", link: "https://tosho.test/view/2", infoHash: Self.hashA),
            sourceId: "seanime:tosho", request: request)
        #expect(pageOnly.link == "https://tosho.test/view/2" && pageOnly.hash == Self.hashA)
        #expect(pageOnly.type == "batch" && pageOnly.isBatch)
        #expect(pageOnly.accuracy == "medium")
        #expect(pageOnly.date == nil)

        #expect(SeanimeTorrentSearch.needsHash(AnimeTorrent(name: "x", link: "https://tosho.test/view/3")))
        #expect(!SeanimeTorrentSearch.needsHash(AnimeTorrent(name: "x", magnetLink: magnet)))
        #expect(SeanimeTorrentSource.providerID(from: "seanime:tosho") == "tosho")
        #expect(SeanimeTorrentSource.providerID(from: "nyaa") == nil)
    }

    @Test func habariMetadataHasSeanimesShape() {
        let parsed = SeanimeHabari.metadata("[Erai-raws] Kusuriya no Hitorigoto 2nd Season - 05 [1080p][HEVC].mkv")
        #expect(parsed["title"] as? String == "Kusuriya no Hitorigoto")
        #expect(parsed["formatted_title"] as? String == "Kusuriya no Hitorigoto")
        #expect(parsed["episode_number"] as? [String] == ["05"])
        #expect(parsed["season_number"] as? [String] == ["2"])
        #expect(parsed["release_group"] as? String == "Erai-raws")
        #expect(parsed["video_resolution"] as? String == "1080p")
        #expect(parsed["file_name"] as? String == "[Erai-raws] Kusuriya no Hitorigoto 2nd Season - 05 [1080p][HEVC].mkv")
        #expect(SeanimeHabari.metadata("[G] Show (01-12)")["episode_number"] as? [String] == ["01", "12"])
    }

    // MARK: - Asking every source

    struct FakeSource: TorrentSearchSource {
        var id: String
        var name: String
        var answer: Result<[TorrentResult], Error>
        /// Found only once this is over.
        var later: (wait: Task<Void, Never>, results: [TorrentResult])?
        func search(_ request: TorrentSearchRequest, found: @escaping ([TorrentResult]) async -> Void) async throws {
            await found(try answer.get())
            guard let later else { return }
            await later.wait.value
            await found(later.results)
        }
    }

    struct Failure: LocalizedError { var errorDescription: String? { "the site is down" } }

    @Test func everySourceIsAskedAndFailuresNamed() async throws {
        let request = try Self.request()
        let sources: [any TorrentSearchSource] = [
            FakeSource(id: "nyaa", name: "Nyaa", answer: .success([TorrentResult(title: "A", link: "", hash: Self.hashA, seeders: 5, sourceId: "nyaa")])),
            FakeSource(id: "seanime:tosho", name: "AnimeTosho", answer: .success([
                TorrentResult(title: "A again", link: "", hash: Self.hashA, seeders: 9, accuracy: "high", sourceId: "seanime:tosho"),
                TorrentResult(title: "B", link: "", hash: Self.hashB, seeders: 1, sourceId: "seanime:tosho"),
            ])),
            FakeSource(id: "broken", name: "Broken", answer: .failure(Failure())),
        ]
        let search = SourceSearch(sources, request) { $0 }
        await search.untilComplete()
        #expect(search.isComplete && search.problems == ["Broken: the site is down"])
        let merged = search.results
        #expect(merged.map(\.hash) == [Self.hashA, Self.hashB])
        #expect(merged.first?.title == "A again" && merged.first?.seeders == 9) // the more accurate copy
        #expect(merged.first?.sourceId == "nyaa") // the source that comes first
    }

    /// A slow source, or a slow part of one, holds nothing up; what it finds joins the results.
    @Test func slowAnswersJoinLater() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let wait = Task { for await _ in gate {} }
        let episode = TorrentResult(title: "03", link: "", hash: Self.hashA, seeders: 5, sourceId: "quick")
        let batch = TorrentResult(title: "01-12", link: "", hash: Self.hashB, seeders: 50, type: "batch", sourceId: "slow")
        let sources: [any TorrentSearchSource] = [
            FakeSource(id: "slow", name: "Slow", answer: .success([]), later: (wait, [batch])),
            FakeSource(id: "quick", name: "Quick", answer: .success([episode])),
        ]
        let search = SourceSearch(sources, try Self.request()) { $0 }
        await search.untilReady()
        // One part of "Slow" came back empty, which says nothing about the rest.
        #expect(!search.allAnswered && !search.isComplete && search.results.map(\.title) == ["03"])
        open.finish()
        await search.untilComplete()
        #expect(search.isComplete && search.allAnswered && search.results.map(\.title) == ["01-12", "03"])

        // Nothing changes once a torrent was picked.
        let (gate2, open2) = AsyncStream.makeStream(of: Void.self)
        let picked = SourceSearch([FakeSource(id: "slow", name: "Slow", answer: .success([episode]),
                                              later: (Task { for await _ in gate2 {} }, [batch]))], try Self.request()) { $0 }
        await picked.untilReady()
        picked.cancel()
        open2.finish()
        await picked.untilComplete()
        #expect(picked.results.map(\.title) == ["03"])
    }

    /// Automatic play waits for a source that hasn't answered at all.
    @Test func aSilentSourceIsNotAnswered() async throws {
        struct Silent: TorrentSearchSource {
            var id = "silent", name = "Silent"
            let wait: Task<Void, Never>
            func search(_ request: TorrentSearchRequest, found: @escaping ([TorrentResult]) async -> Void) async throws {
                await wait.value
                throw Failure()
            }
        }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let episode = TorrentResult(title: "03", link: "", hash: Self.hashA, seeders: 5, sourceId: "quick")
        let search = SourceSearch([Silent(wait: Task { for await _ in gate {} }),
                                   FakeSource(id: "quick", name: "Quick", answer: .success([episode]))], try Self.request()) { $0 }
        await search.untilReady()
        #expect(!search.allAnswered && search.best?.title == "03")
        open.finish()
        await search.untilComplete()
        #expect(search.allAnswered && search.problems == ["Silent: the site is down"])
    }

    /// AnimeTosho asks for 20 seconds and needs more; a short limit is there to try the next mirror.
    @Test func onlyLongLimitsAreExtended() {
        #expect(TorrentSourceTimeout.request(asking: 20) == 45)
        #expect(TorrentSourceTimeout.request(asking: 60) == 60)
        #expect(TorrentSourceTimeout.request(asking: 5) == 5)
    }

    @Test func aSearchWithoutResultsEnds() async throws {
        let search = SourceSearch([FakeSource(id: "a", name: "A", answer: .success([]))], try Self.request()) { $0 }
        await search.untilReady()
        #expect(search.isComplete && search.best == nil)
    }
}

/// In `SeanimeTests`' serialized suite: both swap the shared runtime's `codeLoader`, and separate
/// suites run in parallel.
extension SeanimeTests {
    // MARK: - A provider in the page

    /// Answers the episode it was asked for; its second result has only a page link, so its magnet is looked up.
    static let torrentProviderTS = #"""
    type Settings = { canSmartSearch: boolean; smartSearchFilters: string[]; supportsAdult: boolean; type: string }
    class Provider {
        getSettings(): Settings {
            return { canSmartSearch: true, smartSearchFilters: ["episodeNumber", "resolution", "batch"], supportsAdult: false, type: "main" }
        }
        async smartSearch(opts: any): Promise<any[]> {
            if (opts.batch) return [{ name: "[Fixture] Bocchi (01-12) [" + opts.resolution + "p]", link: "https://fixture.test/batch",
                                      infoHash: "\#(SeanimeTorrentTests.hashB)", isBatch: true, episodeNumber: -1, confirmed: true }]
            const ep = String(opts.episodeNumber).padStart(2, "0")
            // Seanime's parser, answered synchronously by the page's UI delegate.
            const parsed = $habari.parse("[SubsPlease] Bocchi the Rock! - " + ep + " (1080p) [ABCD1234].mkv")
            if (parsed.title !== "Bocchi the Rock!" || parsed.episode_number[0] !== ep || parsed.release_group !== "SubsPlease")
                throw new Error("habari: " + JSON.stringify(parsed))
            return [
                { name: "[Fixture] Bocchi - " + ep + " [" + opts.resolution + "p]", date: "2024-05-01T12:00:00Z", size: 1000,
                  seeders: 7, link: "https://fixture.test/1", episodeNumber: -1, confirmed: opts.anidbEID === 999 },
                { name: "[Fixture] Bocchi - 05 [1080p]", link: "https://fixture.test/5", episodeNumber: 5 },
            ]
        }
        async search(opts: any): Promise<any[]> { return [] }
        async getTorrentMagnetLink(torrent: any): Promise<string> {
            return torrent.link === "https://fixture.test/1" ? "magnet:?xt=urn:btih:\#(SeanimeTorrentTests.hashA)" : ""
        }
        async getTorrentInfoHash(torrent: any): Promise<string> { return "" }
    }
    """#

    @Test func aTorrentProviderRunsEndToEnd() async throws {
        let runtime = SeanimeRuntime.shared
        let previousLoader = runtime.codeLoader
        runtime.codeLoader = { _ in Self.torrentProviderTS }
        let manifest = try #require(try SeanimeTorrentTests.manifests(#"{ "id": "fixture-torrent", "name": "Fixture Torrents", "version": "1.0.0", "type": "anime-torrent-provider", "language": "typescript", "payload": "x" }"#).first)
        let provider = InstalledStreamProvider(manifest: manifest, manifestURL: "https://fixture.test/manifest.json", enabled: true, values: [:])
        runtime.unload(provider.id)
        defer {
            runtime.codeLoader = previousLoader
            runtime.unload(provider.id)
        }

        let settings = try await runtime.torrentSettings(for: provider)
        #expect(settings.canSmartSearch && settings.supports("batch"))
        #expect(runtime.isTorrentSource(provider.id) && !runtime.isTorrentSource("another"))

        let search = SourceSearch([SeanimeTorrentSource(provider: provider)], try SeanimeTorrentTests.request()) { $0 }
        await search.untilComplete()
        // The parts may come in either order.
        let results = search.results.sorted { !$0.isBatch && $1.isBatch }
        // Episode 3 (its magnet looked up) and the batch; episode 5 is dropped.
        #expect(results.map(\.title) == ["[Fixture] Bocchi - 03 [1080p]", "[Fixture] Bocchi (01-12) [1080p]"])
        let episode = try #require(results.first)
        #expect(episode.hash == SeanimeTorrentTests.hashA && episode.link.hasPrefix("magnet:"))
        #expect(episode.accuracy == "high") // found by the AniDB episode id
        #expect(episode.sourceId == "seanime:fixture-torrent")
        #expect(results[1].isBatch && results[1].hash == SeanimeTorrentTests.hashB)
    }
}
