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
@Suite(.serialized) struct SeanimeTests {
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
    }

    // MARK: - Matching

    @Test func bestResultIsTheClosestTitle() {
        let results = [StreamSearchResult(id: "movie", title: "Bocchi the Rock! Movie"),
                       StreamSearchResult(id: "tv", title: "Bocchi the Rock!"),
                       StreamSearchResult(id: "other", title: "Rock Bocchi")]
        #expect(StreamMatcher.bestResult(results, titles: ["BOCCHI THE ROCK!", "Botchi za Rokku!"])?.id == "tv")
        // One result is always taken, however far it is.
        #expect(StreamMatcher.bestResult([StreamSearchResult(id: "x", title: "Something else")], titles: ["Bocchi"])?.id == "x")
        #expect(StreamMatcher.bestResult([], titles: ["Bocchi"]) == nil)
    }

    @Test func episodeAndQualityPicks() {
        let episodes = [StreamEpisode(id: "a", number: 1), StreamEpisode(id: "b", number: 2)]
        #expect(StreamMatcher.episode(2, in: episodes, isMovie: false)?.id == "b")
        #expect(StreamMatcher.episode(3, in: episodes, isMovie: false) == nil)
        #expect(StreamMatcher.episode(1, in: [StreamEpisode(id: "m", number: 0)], isMovie: true)?.id == "m")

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

    // MARK: - ChromeDP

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
