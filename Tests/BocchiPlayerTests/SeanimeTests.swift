//
//  SeanimeTests.swift
//  BocchiPlayerTests
//
//  Seanime online-streaming providers: manifests and settings, the matcher, a TypeScript provider
//  run for real in the extension page (its fetches answered by `SeanimeFixtureProtocol`), and
//  ChromeDP against a page served on the loopback interface.
//

import Foundation
import KitaCore
import Network
import Testing
@testable import BocchiPlayer

/// Answers https://seanime.test/… for the fixture provider.
final class SeanimeFixtureProtocol: URLProtocol {
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "seanime.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let path = request.url?.path ?? ""
        var status = 200
        var type = "text/html"
        var body = ""
        var extra: [String: String] = [:]
        if path == "/search" {
            body = """
            <html><body>
              <div class="item" data-id="bocchi"><a href="/anime/bocchi"> Bocchi the Rock! </a></div>
              <div class="item" data-id="bocchi-movie"><a href="/anime/bocchi-movie">Bocchi the Rock! Movie</a></div>
            </body></html>
            """
            extra["Set-Cookie"] = "session=abc; Path=/"
        } else if path.hasPrefix("/episodes/") {
            type = "application/json"
            body = #"{"eps":[1,2,3]}"#
        } else {
            status = 404
        }
        var fields = ["Content-Type": type]
        fields.merge(extra) { $1 }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct SeanimeTests {
    // MARK: - Manifests and settings

    static let manifestJSON = """
    {
      "id": "fixture-stream", "name": "Fixture Stream", "version": "1.2.0", "type": "onlinestream-provider",
      "language": "typescript", "lang": "en", "author": "nobody", "payload": "class Provider {}",
      "userConfig": { "version": 1, "fields": [
        { "type": "select", "name": "baseUrl", "label": "Mirror", "default": "https://seanime.test",
          "options": [{ "value": "https://seanime.test", "label": "Main" }, { "value": "https://mirror.test", "label": "Mirror" }] },
        { "type": "switch", "name": "loadSubtitles", "label": "Subtitles", "default": true },
        { "type": "text", "name": "quality", "label": "Quality", "default": "1080" }
      ] }
    }
    """

    @Test func manifestDecodesAndMapsFields() throws {
        let manifests = try #require(StreamProviderStore.manifests(in: Data(Self.manifestJSON.utf8)))
        #expect(manifests.count == 1)
        let manifest = manifests[0]
        #expect(manifest.isTypeScript)
        #expect(manifest.type == SeanimeManifest.onlineStreamType)
        let fields = manifest.userConfig?.fields ?? []
        #expect(fields.map(\.name) == ["baseUrl", "loadSubtitles", "quality"])
        #expect(fields[1].default == "true")
        #expect(fields.map(\.sourceSetting.type) == ["dropdown", "toggle", "text"])
        #expect(fields[1].sourceSetting.default == .bool(true))
    }

    @Test func otherDocumentsAreNotManifests() {
        #expect(StreamProviderStore.manifests(in: Data(#"[{"id":"x","name":"X","main":"a.js","type":"torrent"}]"#.utf8)) == nil)
        #expect(StreamProviderStore.manifests(in: Data("not json".utf8)) == nil)
    }

    @Test func placeholdersTakeSavedValuesThenDefaults() throws {
        let manifest = try #require(StreamProviderStore.manifests(in: Data(Self.manifestJSON.utf8))?.first)
        let provider = InstalledStreamProvider(manifest: manifest, manifestURL: "x", enabled: true, values: ["quality": "720"])
        let code = "const a = '{{baseUrl}}'; const b = '{{quality}}'; const c = '{{loadSubtitles}}'; const d = '{{unknown}}'"
        let out = InstalledStreamProvider.substitutingPlaceholders(in: code, fields: provider.fields, values: provider.effectiveValues)
        #expect(out == "const a = 'https://seanime.test'; const b = '720'; const c = 'true'; const d = '{{unknown}}'")
    }

    @Test func providerAnswersDecodeLeniently() throws {
        let json = #"{"server":"HD","headers":{"Referer":"https://x/","Bad":1},"videoSources":[{"url":"https://v/m.m3u8","type":"m3u8","quality":1080,"subtitles":[{"url":"https://s/en.vtt","language":"English","isDefault":true},{"nourl":1}]},{"type":"mp4"}]}"#
        let server = try JSONDecoder().decode(StreamEpisodeServer.self, from: Data(json.utf8))
        #expect(server.headers == ["Referer": "https://x/"])
        #expect(server.videoSources.count == 1)
        #expect(server.videoSources[0].quality == "1080")
        #expect(server.videoSources[0].subtitles.count == 1)
        let episode = try JSONDecoder().decode(StreamEpisode.self, from: Data(#"{"id":5,"number":"2","url":"u","extra":"kept"}"#.utf8))
        #expect(episode.id == "5" && episode.number == 2)
        // Given back to the provider as it came, extra fields included.
        let back = String(data: try JSONEncoder().encode(episode), encoding: .utf8) ?? ""
        #expect(back.contains("\"extra\":\"kept\""))
    }

    @Test func fontListsReachThePlayer() async throws {
        let json = #"{"server":"Auto","headers":{"Referer":"https://site.test/"},"fonts":["https://site.test/fonts/a",{"url":"https://site.test/fonts/b"},"file:///etc/x",3],"videoSources":[{"url":"https://v.test/m.m3u8","type":"m3u8","quality":"auto","fonts":["https://site.test/fonts/a","https://site.test/fonts/c"]}]}"#
        let server = try JSONDecoder().decode(StreamEpisodeServer.self, from: Data(json.utf8))
        #expect(server.fonts == ["https://site.test/fonts/a", "https://site.test/fonts/b"])
        let video = try #require(server.videoSources.first)
        #expect(video.fonts == ["https://site.test/fonts/a", "https://site.test/fonts/c"])
        let candidate = StreamCandidate(providerId: "p", providerName: "P", server: "Auto", headers: server.headers,
                                        video: video, dub: false, fonts: server.fonts)
        let source = await candidate.playbackSource()
        #expect(source.fontURLs.map(\.absoluteString) == ["https://site.test/fonts/a", "https://site.test/fonts/b", "https://site.test/fonts/c"])
        #expect(source.httpHeaders["Referer"] == "https://site.test/")
        #expect(source.isHLS)
        // HLS by the provider's word, with nothing in the address to tell.
        var plain = candidate
        plain.video = StreamVideoSource(url: "https://proxy.test/stream?id=1", type: "m3u8", quality: "auto")
        #expect(await plain.playbackSource().isHLS)
        plain.video.type = "mp4"
        #expect(await !plain.playbackSource().isHLS)
    }

    /// What a user typed can be an API key; defaults, choices and short numbers aren't hidden.
    @Test func typedSettingsAreSecret() throws {
        var provider = try Self.fixtureProvider()
        #expect(provider.secretValues.isEmpty)
        provider.values = ["baseUrl": "https://mirror.test", "loadSubtitles": "false", "quality": "720"]
        #expect(provider.secretValues.isEmpty)
        provider.values["quality"] = "k3y-abcdef"
        #expect(provider.secretValues == ["k3y-abcdef"])
        provider.values["quality"] = "https://private.test/"
        #expect(provider.secretValues == ["https://private.test"])
    }

    // MARK: - The resolver's choices

    @Test func aPickedDubLastsPastItsEpisode() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("seanime-resolver-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("stream-matches.json")
        let resolver = StreamResolver(store: StreamProviderStore(folder: nil), file: file)
        let setting = StreamResolver.wantsDub
        var candidate = StreamCandidate(providerId: "p", providerName: "P", server: "s", headers: [:],
                                        video: StreamVideoSource(url: "https://v.test/a.mp4", type: "mp4", quality: ""), dub: !setting)
        resolver.override(candidate, mediaId: 1, episode: 1)
        #expect(resolver.wantsDub(mediaId: 1) == !setting)
        #expect(resolver.wantsDub(mediaId: 2) == setting)
        #expect(StreamResolver(store: StreamProviderStore(folder: nil), file: file).wantsDub(mediaId: 1) == !setting)
        candidate.dub = setting
        resolver.override(candidate, mediaId: 1, episode: 2)
        #expect(resolver.mode(for: 1) == .stream(provider: "p"))

        // Files saved before the choice was kept still load.
        let old = try JSONDecoder().decode(EpisodeMode.self, from: Data(#"{"stream":{"provider":"p"}}"#.utf8))
        #expect(old == .stream(provider: "p", dub: nil))
    }

    /// A host that ignores Range sends the whole file; only the start is read.
    @Test func filesFromHostsWithoutRangesPass() async throws {
        let server = try LoopbackPage()
        let port = try await server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let start = Date()
        #expect(await StreamResolver.check(StreamVideoSource(url: base + "/endless.mp4", type: "mp4", quality: ""), headers: [:]) == nil)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(await StreamResolver.check(StreamVideoSource(url: base + "/a.m3u8", type: "m3u8", quality: ""), headers: [:]) == nil)
        #expect(await StreamResolver.check(StreamVideoSource(url: base + "/", type: "m3u8", quality: ""), headers: [:]) == "the playlist is not HLS")
    }

    // MARK: - Matching

    @Test func bestResultIsTheClosestTitle() {
        let results = [StreamSearchResult(id: "movie", title: "Bocchi the Rock! Movie"),
                       StreamSearchResult(id: "tv", title: "Bocchi the Rock!"),
                       StreamSearchResult(id: "other", title: "Rock Bocchi")]
        #expect(StreamMatcher.bestResult(results, titles: ["BOCCHI THE ROCK!", "Botchi za Rokku!"])?.id == "tv")
        // The closest is taken, however far it is; without the user, only one that is close.
        #expect(StreamMatcher.bestResult([StreamSearchResult(id: "x", title: "Something else")], titles: ["Bocchi"])?.id == "x")
        #expect(StreamMatcher.bestResult([], titles: ["Bocchi"]) == nil)
        let titles = ["Bocchi the Rock!", "BOCCHI THE ROCK!", "ぼっち・ざ・ろっく！"]
        #expect(StreamMatcher.confidentResult(results, titles: titles)?.id == "tv")
        #expect(StreamMatcher.confidentResult([StreamSearchResult(id: "x", title: "Rock Lee no Seishun")], titles: titles) == nil)
        #expect(StreamMatcher.confidentResult([StreamSearchResult(id: "x", title: "Boruto")], titles: titles) == nil)
        for title in ["Bocchi the Rock! (Dub)", "BOCCHI THE ROCK (2022) [TV]", "bocchi-the-rock", "ぼっち・ざ・ろっく!"] {
            #expect(StreamMatcher.confidentResult([StreamSearchResult(id: "x", title: title)], titles: titles) != nil, "\(title)")
        }
    }

    @Test func episodeAndQualityPicks() {
        let episodes = [StreamEpisode(id: "a", number: 1), StreamEpisode(id: "b", number: 2)]
        #expect(StreamMatcher.episode(2, in: episodes, isMovie: false)?.id == "b")
        #expect(StreamMatcher.episode(3, in: episodes, isMovie: false) == nil)
        #expect(StreamMatcher.episode(1, in: [StreamEpisode(id: "m", number: 0)], isMovie: true)?.id == "m")
        // Newest first, with a recap: 12 is 12, not 12.5.
        let listed = try? JSONDecoder().decode([StreamEpisode].self, from: Data(#"[{"id":"13","number":13},{"id":"recap","number":12.5},{"id":"12","number":"12"}]"#.utf8))
        #expect(StreamMatcher.episode(12, in: listed ?? [], isMovie: false)?.id == "12")

        let videos = [StreamVideoSource(url: "https://v/720.m3u8", type: "m3u8", quality: "720p"),
                      StreamVideoSource(url: "https://v/1080.m3u8", type: "m3u8", quality: "1080p"),
                      StreamVideoSource(url: "https://v/master.m3u8", type: "m3u8", quality: "auto")]
        #expect(StreamMatcher.video(videos, preferred: "1080")?.quality == "1080p")
        #expect(StreamMatcher.video(videos, preferred: "2160")?.quality == "auto")
        #expect(StreamMatcher.video(Array(videos.prefix(2)), preferred: "")?.quality == "1080p")
        #expect(StreamMatcher.levenshtein("kitten", "sitting") == 3)
    }

    @Test func subtitleLabelsBecomeLanguageCodes() {
        #expect(StreamResolver.languageCode("English") == "eng")
        #expect(StreamResolver.languageCode("Portuguese (Brazil)") == "por")
        #expect(StreamResolver.languageCode("en") == "eng")
        #expect(StreamResolver.languageCode("") == nil)
        #expect(StreamResolver.subtitleFormat(of: Data("\u{FEFF}WEBVTT\n\n00:00.000 --> 00:01.000\nHi".utf8)) == "vtt")
        #expect(StreamResolver.subtitleFormat(of: Data("1\n00:00:00,000 --> 00:00:01,000\nHi".utf8)) == "srt")
        #expect(StreamResolver.subtitleFormat(of: Data("[Script Info]\nTitle: x".utf8)) == "ass")
    }

    // MARK: - Running a provider

    static let providerTS = """
    type Dict = { [key: string]: string }
    interface Box<T> { value: T }

    class Provider {
      private base: string = "{{baseUrl}}"
      declare unused: Map<string, string>

      getSettings(): Settings {
        return { episodeServers: ["one", "broken"], supportsDub: true }
      }

      async search(opts: SearchOptions): Promise<SearchResult[]> {
        const res = await fetch(this.base + "/search?q=" + encodeURIComponent(opts.query), { timeout: 5, headers: { "X-Test": "1" } })
        if (!res.ok) throw new Error("status " + res.status)
        const $ = LoadDoc(res.text())
        const out: SearchResult[] = []
        $("div.item").each((i: number, el: DocSelection) => {
          out.push({ id: el.attr("data-id")!, title: el.find("a").text().trim(), url: el.find("a").attr("href") as string,
                     subOrDub: opts.dub ? "dub" : "sub" })
        })
        if ($("div.item").length() !== 2 || !($("div.item").length > 0)) throw new Error("length")
        if ($("a:contains('Movie')").attr("href") !== "/anime/bocchi-movie") throw new Error("contains")
        if (res.headers["content-type"] !== "text/html" || res.cookies["session"] !== "abc") throw new Error("headers " + JSON.stringify(res.headers))
        $store.set("query", opts.query)
        return out
      }

      async findEpisodes(id: string): Promise<EpisodeDetails[]> {
        const res = await fetch(this.base + "/episodes/" + id)
        const data = res.json() as Box<number[]> & { eps: number[] }
        if (fetch === undefined || res.json() === null) throw new Error("json")
        if ((await fetch(this.base + "/missing")).json() !== null) throw new Error("non-JSON body is null")
        return data.eps.map<EpisodeDetails>((n) => ({ id: id + "-" + n, number: n, url: "", title: "Ep " + n + " " + $store.get("query") }))
      }

      async findEpisodeServer(episode: EpisodeDetails, server: string): Promise<EpisodeServer> {
        if (server === "broken") throw "the broken server"
        const iv = CryptoJS.enc.Utf8.parse("abcdef9876543210")
        const video = CryptoJS.AES.decrypt("XH2CjF6m/G1CCHmBeMBrp9/EAsm+MzpJYsyrLeehPmHMkKP82Ww4qDjLDFYwHdJV",
                                           "0123456789abcdef0123456789abcdef", { iv }).toString(CryptoJS.enc.Utf8)
        const subs = CryptoJS.AES.decrypt("U2FsdGVkX19UxfhfP12HYQoL1ehvJW8t9gykdw1YlXJRCqByO+71NnKV8WGTrRXvHpsegT4MV8gX5P/7l208yQ==",
                                          "secret").toString(CryptoJS.enc.Utf8)
        const round = CryptoJS.AES.decrypt(CryptoJS.AES.encrypt("round trip", "short key").toString(), "short key").toString(CryptoJS.enc.Utf8)
        if (round !== "round trip") throw new Error("round trip: " + round)
        const hex = CryptoJS.enc.Hex.stringify(CryptoJS.enc.Utf8.parse("hi"))
        const b64 = Buffer.from("hello").toString("base64")
        const extras: Dict = { hex, b64, ep: String(episode.number), pref: String($getUserPreference("quality")) }
        return {
          server,
          headers: { Referer: this.base + "/", "X-Extras": JSON.stringify(extras) },
          videoSources: [{ url: video, type: "m3u8", quality: $getUserPreference("quality") + "p",
                           subtitles: [{ id: "en", url: subs, language: "English", isDefault: true }] }],
        }
      }
    }
    """

    static func fixtureProvider() throws -> InstalledStreamProvider {
        let manifest = try #require(StreamProviderStore.manifests(in: Data(Self.manifestJSON.utf8))?.first)
        return InstalledStreamProvider(manifest: manifest, manifestURL: "https://seanime.test/manifest.json", enabled: true, values: [:])
    }

    static func media() throws -> ALMedia {
        try JSONDecoder().decode(ALMedia.self, from: Data(#"{"id":130003,"idMal":47917,"title":{"romaji":"Bocchi the Rock!","english":"BOCCHI THE ROCK!"},"format":"TV","status":"FINISHED","episodes":12,"startDate":{"year":2022,"month":10,"day":9}}"#.utf8))
    }

    @Test func typeScriptProviderRunsEndToEnd() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SeanimeFixtureProtocol.self]
        let previousSession = SeanimeFetch.session
        SeanimeFetch.session = URLSession(configuration: configuration)
        let runtime = SeanimeRuntime.shared
        let previousLoader = runtime.codeLoader
        runtime.codeLoader = { _ in Self.providerTS }
        defer {
            SeanimeFetch.session = previousSession
            runtime.codeLoader = previousLoader
            runtime.unload("fixture-stream")
        }
        SeanimeFixtureProtocol.requests = []
        let provider = try Self.fixtureProvider()
        runtime.unload(provider.id)

        let settings = try await runtime.settings(for: provider)
        #expect(settings.episodeServers == ["one", "broken"])
        #expect(settings.supportsDub)

        let results = try await runtime.search(provider, StreamSearchOptions(media: try Self.media(), query: "Bocchi the Rock!", dub: false))
        #expect(results.map(\.id) == ["bocchi", "bocchi-movie"])
        #expect(results.first?.title == "Bocchi the Rock!")
        let first = try #require(SeanimeFixtureProtocol.requests.first)
        #expect(first.value(forHTTPHeaderField: "X-Test") == "1")
        #expect(first.value(forHTTPHeaderField: "User-Agent")?.contains("Safari") == true)
        #expect(first.url?.query?.contains("q=Bocchi") == true)

        let episodes = try await runtime.findEpisodes(provider, id: "bocchi")
        #expect(episodes.map(\.number) == [1, 2, 3])
        #expect(episodes.first?.title == "Ep 1 Bocchi the Rock!")

        let server = try await runtime.findEpisodeServer(provider, episode: episodes[1], server: "one")
        #expect(server.headers["Referer"] == "https://seanime.test/")
        let video = try #require(server.videoSources.first)
        #expect(video.url == "https://seanime.test/video/master.m3u8")
        #expect(video.quality == "1080p")
        #expect(video.subtitles.first?.url == "https://seanime.test/subs/en.vtt")
        let extras = server.headers["X-Extras"] ?? ""
        #expect(extras.contains(#""hex":"6869""#))
        #expect(extras.contains(#""b64":"aGVsbG8=""#))
        #expect(extras.contains(#""ep":"2""#))
        #expect(extras.contains(#""pref":"1080""#))

        await #expect(throws: (any Error).self) {
            _ = try await runtime.findEpisodeServer(provider, episode: episodes[0], server: "broken")
        }
        do {
            _ = try await runtime.findEpisodeServer(provider, episode: episodes[0], server: "broken")
        } catch {
            #expect(error.localizedDescription == "the broken server")
        }
    }

    @Test func badCodeReportsAProblem() async throws {
        let runtime = SeanimeRuntime.shared
        let previousLoader = runtime.codeLoader
        runtime.codeLoader = { _ in "class Provider { search( {" }
        defer {
            runtime.codeLoader = previousLoader
            runtime.unload("fixture-stream")
        }
        let provider = try Self.fixtureProvider()
        runtime.unload(provider.id)
        await #expect(throws: (any Error).self) { try await runtime.settings(for: provider) }
        #expect(StreamProviderStore.shared.problems[provider.id] != nil)
        StreamProviderStore.shared.problems[provider.id] = nil
    }

    /// Seanime's `redirect` option, against a real HTTP server (stub protocols don't redirect as
    /// the network does).
    @Test func fetchRedirectModes() async throws {
        let server = try LoopbackPage()
        let port = try await server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let followed = await SeanimeFetch.perform(["url": base + "/redirect", "redirect": "follow"])
        #expect(followed["status"] as? Int == 200)
        #expect((followed["url"] as? String)?.hasSuffix("/landing") == true)
        #expect(followed["redirected"] as? Bool == true)
        let manual = await SeanimeFetch.perform(["url": base + "/redirect", "redirect": "manual"])
        #expect(manual["status"] as? Int == 302)
        #expect((manual["headers"] as? [String: String])?["Location"] == "/landing")
        let refused = await SeanimeFetch.perform(["url": base + "/redirect", "redirect": "error"])
        #expect((refused["error"] as? String)?.contains("redirect") == true)
        let other = await SeanimeFetch.perform(["url": "file:///etc/hosts"])
        #expect(other["error"] != nil)
    }

    /// Runs `code` as a provider for `body`.
    func withProvider(_ id: String, _ code: String, values: [String: String] = [:],
                      _ body: (SeanimeRuntime, InstalledStreamProvider) async throws -> Void) async throws {
        let runtime = SeanimeRuntime.shared
        let previousLoader = runtime.codeLoader
        runtime.codeLoader = { _ in code }
        defer {
            runtime.codeLoader = previousLoader
            runtime.unload(id)
        }
        var manifest = try #require(StreamProviderStore.manifests(in: Data(Self.manifestJSON.utf8))?.first)
        manifest.id = id
        manifest.language = "javascript"
        runtime.unload(id)
        try await body(runtime, InstalledStreamProvider(manifest: manifest, manifestURL: "x", enabled: true, values: values))
    }

    /// A provider whose `search` runs `script`.
    static func searchProvider(_ script: String) -> String {
        "class Provider { getSettings() { return { episodeServers: ['x'], supportsDub: false } } async search(opts) { \(script) } }"
    }

    /// Go's bytes are a plain array in Seanime. Providers that decrypt an answer check for one.
    @Test func aResponsesBodyIsAnArray() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SeanimeFixtureProtocol.self]
        let previousSession = SeanimeFetch.session
        SeanimeFetch.session = URLSession(configuration: configuration)
        defer { SeanimeFetch.session = previousSession }
        let code = Self.searchProvider(#"""
        const res = await fetch('https://seanime.test/episodes/x')
        return [Array.isArray(res.body), res.body.length, new Uint8Array(res.body)[0], res.body.slice(0, 2).concat([1]).join(),
                Buffer.from(res.body).toString(), res.text(), res.json().eps.length].map((title, i) => ({ id: String(i), title: String(title) }))
        """#)
        try await withProvider("fixture-body", code) { runtime, provider in
            let results = try await runtime.search(provider, StreamSearchOptions(media: try Self.media(), query: "x", dub: false))
            #expect(results.map(\.title) == ["true", "15", "123", "123,34,1", #"{"eps":[1,2,3]}"#, #"{"eps":[1,2,3]}"#, "3"])
        }
    }

    @Test func selectionsFollowGoquery() async throws {
        let code = Self.searchProvider(#"""
        const $ = LoadDoc(`<div id="outer"><div id="inner"><h3>Season 1</h3><h3 class="b">Season 2</h3>
          <ul><li>one</li><li>two</li><li>three</li></ul><p id="row"><b>x</b></p></div></div>`)
        const row = $('#row')
        return [
          $('ul li:first-child').text(), $('ul li:last-child').text(), $('ul li:first-of-type').text(), $('ul li:last-of-type').text(),
          $('ul li:first').text(), $('ul li:last').text(), $('ul li:eq(1)').text(), $('li:first-child:contains(one)').text(),
          row.prevAll('h3').first().text(), row.prevUntil('h3.b').first().text().trim(), row.prevAll().filter('h3').first().text(),
          row.find('b').parents('div').first().attr('id'), row.find('b').parentsUntil('body').first().attr('id'),
          row.prevAll('ul').length() + '', $('h3').first().text(),
        ].map((title, i) => ({ id: String(i), title }))
        """#)
        try await withProvider("fixture-doc", code) { runtime, provider in
            let results = try await runtime.search(provider, StreamSearchOptions(media: try Self.media(), query: "x", dub: false))
            #expect(results.map(\.title) == ["one", "three", "one", "three", "one", "three", "two", "one",
                                             "Season 2", "onetwothree", "Season 2", "inner", "row", "1", "Season 1"])
        }
    }

    @Test func whatProvidersPrintHidesTypedSettings() async throws {
        let key = "k3y-\(UUID().uuidString)"
        try await withProvider("fixture-secret", Self.searchProvider("return []"), values: ["quality": key]) { runtime, provider in
            _ = try await runtime.settings(for: provider)
            #expect(LogScrubber.scrub("[x] key=\(key)") == "[x] key=\(LogScrubber.placeholder)")
        }
    }

    /// The page's process dying (here ended on purpose) costs at most the call it was answering.
    @Test func aDeadPageIsReplaced() async throws {
        try await withProvider("fixture-crash", Self.searchProvider("return [{ id: 'a', title: 'alive' }]")) { runtime, provider in
            let options = StreamSearchOptions(media: try Self.media(), query: "x", dub: false)
            #expect(try await runtime.search(provider, options).first?.title == "alive")
            let page = try await ExtensionRuntime.shared.page()
            try #require(page.responds(to: NSSelectorFromString("_webProcessIdentifier")))
            let process = try #require(page.value(forKey: "_webProcessIdentifier") as? pid_t)
            try #require(process > 0)
            kill(process, SIGKILL)
            for _ in 0..<100 where try await ExtensionRuntime.shared.page() === page { try await Task.sleep(for: .milliseconds(50)) }
            // Required: a call to the dead page would never answer.
            try #require(try await ExtensionRuntime.shared.page() !== page)
            #expect(try await runtime.search(provider, options).first?.title == "alive")
        }
    }

    // MARK: - ChromeDP

    /// Browsers a failed call left open are closed with it, so others needn't wait for them.
    @Test func aFailedCallClosesItsBrowsers() async throws {
        let code = Self.searchProvider("""
        const a = await ChromeDP.newBrowser({ timeout: 5 }); const b = await ChromeDP.newBrowser({ timeout: 5 })
        if (opts.query === 'agent') return [{ id: '1', title: await a.evaluate('navigator.userAgent') }]
        if (opts.query === 'third') {
          try { await ChromeDP.newBrowser({ timeout: 0.3 }) } catch (e) { return [{ id: '1', title: e.message }] }
        }
        throw new Error('gave up')
        """)
        try await withProvider("fixture-leak", code) { runtime, provider in
            let media = try Self.media()
            for _ in 0..<2 {
                await #expect(throws: (any Error).self) {
                    try await runtime.search(provider, StreamSearchOptions(media: media, query: "fail", dub: false))
                }
                #expect(ChromeDPHost.shared.openBrowserCount == 0)
            }
            let third = try await runtime.search(provider, StreamSearchOptions(media: media, query: "third", dub: false))
            #expect(third.first?.title.contains("waiting for a free browser") == true)
            #expect(ChromeDPHost.shared.openBrowserCount == 0)
            let agent = try await runtime.search(provider, StreamSearchOptions(media: media, query: "agent", dub: false))
            #expect(agent.first?.title == SeanimeFetch.safariUserAgent)
        }
    }

    static let chromeProviderJS = """
    class Provider {
      getSettings() { return { episodeServers: ["x"], supportsDub: false } }
      async search(opts) {
        const browser = await ChromeDP.newBrowser({ timeout: 10 })
        const seen = []
        browser.listenTarget((event) => {
          if (event.method === "Network.requestWillBeSent") seen.push(event.params.request.url)
        })
        try {
          await browser.navigate(opts.query)
          await browser.waitVisible("#ready")
          const title = await browser.evaluate("document.title")
          const text = await browser.text("#ready")
          const attr = await browser.attribute("#ready", "data-v")
          for (let i = 0; i < 40 && !seen.some((u) => u.endsWith("/video.m3u8")); i++) await browser.sleep(50)
          return [{ id: title, title: text + "|" + attr, url: seen.find((u) => u.endsWith("/video.m3u8")) || "", subOrDub: "sub" }]
        } finally {
          await browser.close()
        }
      }
      async findEpisodes(id) { return [] }
      async findEpisodeServer(episode, server) { return null }
    }
    """

    @Test func chromeDPDrivesAHiddenPage() async throws {
        let server = try LoopbackPage()
        let port = try await server.start()
        defer { server.stop() }
        let runtime = SeanimeRuntime.shared
        let previousLoader = runtime.codeLoader
        runtime.codeLoader = { _ in Self.chromeProviderJS }
        defer {
            runtime.codeLoader = previousLoader
            runtime.unload("fixture-chrome")
        }
        var manifest = try #require(StreamProviderStore.manifests(in: Data(Self.manifestJSON.utf8))?.first)
        manifest.id = "fixture-chrome"
        manifest.language = "javascript"
        let provider = InstalledStreamProvider(manifest: manifest, manifestURL: "x", enabled: true, values: [:])
        runtime.unload(provider.id)

        let results = try await runtime.search(provider, StreamSearchOptions(media: try Self.media(), query: "http://127.0.0.1:\(port)/", dub: false))
        let result = try #require(results.first)
        #expect(result.id == "Fixture Page")
        #expect(result.title == "Ready|42")
        #expect(result.url == "http://127.0.0.1:\(port)/video.m3u8")
        #expect(ChromeDPHost.shared.openBrowserCount == 0)
    }
}

/// A tiny HTTP server on 127.0.0.1: "/" is a page that shows #ready after a moment and asks for
/// /video.m3u8 with XHR; everything else is a small playlist.
final class LoopbackPage: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LoopbackPage")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body: String
                let type: String
                if path == "/redirect" {
                    let response = "HTTP/1.1 302 Found\r\nLocation: /landing\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                if path == "/endless.mp4" {
                    // A big file sent whole, Range or not, and never finished.
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 700000000\r\n\r\n"
                    connection.send(content: Data(head.utf8) + Data(count: 65536), completion: .contentProcessed { _ in })
                    return
                }
                if path == "/slow-manifest" {
                    let manifest = #"{"id":"slow","name":"slow name","version":"2.0.0","type":"onlinestream-provider","payload":"class Provider {}"}"#
                    let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(manifest.utf8.count)\r\nConnection: close\r\n\r\n\(manifest)"
                    queue.asyncAfter(deadline: .now() + 0.5) {
                        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    }
                    return
                }
                if path == "/" {
                    type = "text/html"
                    body = """
                    <!doctype html><html><head><title>Fixture Page</title></head><body>
                    <div id="ready" data-v="42" style="display:none">Ready</div>
                    <script>
                    setTimeout(() => {
                      document.getElementById('ready').style.display = 'block'
                      const x = new XMLHttpRequest(); x.open('GET', '/video.m3u8'); x.send()
                    }, 150)
                    </script></body></html>
                    """
                } else {
                    type = "application/vnd.apple.mpegurl"
                    body = "#EXTM3U\n"
                }
                let response = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.take() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.take() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}
