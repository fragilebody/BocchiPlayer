//
//  ExtensionTests.swift
//  BocchiPlayerTests
//
//  A Shiru-format extension, written to a temporary folder, loaded and queried for real in the
//  WKWebView runtime. Its fetches are answered by `FixtureProtocol`.
//

import Foundation
import Testing
@testable import BocchiPlayer

/// Answers https://fixture.test/… with canned search results.
final class FixtureProtocol: URLProtocol {
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let body = """
        [{"title":"[SubsPlease] Bocchi the Rock! - 05 (1080p) [ABCD1234].mkv","link":"magnet:?xt=urn:btih:\(String(repeating: "a", count: 40))","hash":"\(String(repeating: "A", count: 40))","seeders":120},
         {"title":"[Other] Bocchi the Rock! - 04 (720p).mkv","link":"magnet:?xt=urn:btih:\(String(repeating: "b", count: 40))","hash":"\(String(repeating: "b", count: 40))","seeders":"8"}]
        """
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
@Suite(.serialized) struct ExtensionTests {
    static func writeFixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bocchi-ext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sources"), withIntermediateDirectories: true)
        try """
        [{ "id": "fixture", "name": "Fixture", "version": "1.0.0", "main": "sources/fixture", "update": "gh:nobody/fixture",
           "type": "torrent", "settings": [{ "type": "text", "key": "prefix", "label": "Prefix", "default": "def" }] }]
        """.write(to: dir.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
        try """
        export default class Base {
          prefix () { return this.settings.prefix ?? '' }
        }
        """.write(to: dir.appendingPathComponent("sources/base.js"), atomically: true, encoding: .utf8)
        try """
        import Base from './base.js'
        export default new class Fixture extends Base {
          settings = {}
          async validate () { return true }
          async single (query) {
            const res = await fetch('https://fixture.test/search?q=' + encodeURIComponent(this.prefix() + query.titles[0]) + '&ep=' + query.episode, { headers: { 'X-Test': '1' } })
            if (!res.ok) throw new Error('bad status ' + res.status)
            const items = await res.json()
            const parsed = await this.anitomyscript(items.map(i => i.title))
            return items.map((item, n) => ({
              title: item.title, link: item.link, hash: item.hash, seeders: item.seeders, leechers: 1, downloads: 2,
              size: 1000, date: new Date('2026-01-01T00:00:00Z'), accuracy: 'high',
              type: Number(parsed[n].episode_number) === query.episode ? 'best' : undefined
            }))
          }
          async batch () { throw new Error('no batches here') }
          async movie () { return [] }
        }
        """.write(to: dir.appendingPathComponent("sources/fixture.js"), atomically: true, encoding: .utf8)
        return dir
    }

    @Test func manifestAddressesResolve() {
        #expect(ExtensionStore.manifestFetchURL("gh:user/repo/ext")?.absoluteString == "https://esm.sh/gh/user/repo/ext/index.json")
        #expect(ExtensionStore.manifestFetchURL("npm:some-pkg")?.absoluteString == "https://esm.sh/some-pkg/index.json")
        #expect(ExtensionStore.codeURL("sources/example", manifest: "gh:RockinChaos/Shiru/extensions")
                == "https://esm.sh/gh/RockinChaos/Shiru/extensions/sources/example")
        #expect(ExtensionStore.codeURL("./src/a.js", manifest: "https://host.test/repo/index.json") == "https://host.test/repo/src/a.js")
        #expect(ExtensionStore.codeURL("../x", manifest: "/tmp/ext/index.json") == "file:///tmp/x.js")
        // A manifest from the web can't send the code to a file on this Mac.
        #expect(ExtensionStore.codeURL("file:///Users/me/.ssh/id_ed25519", manifest: "https://host.test/index.json") == nil)
        #expect(ExtensionStore.codeURL("file:///tmp/ext/a.js", manifest: "/tmp/ext/index.json") == "file:///tmp/ext/a.js")
        #expect(ExtensionStore.isNewer("1.2.10", than: "1.2.9"))
        #expect(!ExtensionStore.isNewer("1.0.0", than: "1.0.0"))
    }

    @Test func localModulesStayInTheirSourcesFolders() {
        let source = InstalledSource(config: SourceConfig(id: "x", name: "X", version: "1", main: FlexibleStrings(["a"])),
                                     manifestURL: "/tmp/ext", codeURLs: ["file:///tmp/ext/sources/a.js"],
                                     enabled: true, settings: [:])
        let folders = ExtensionStore.localFolders(of: source)
        #expect(ExtensionStore.isInside(URL(fileURLWithPath: "/tmp/ext/sources/base.js"), folders: folders))
        #expect(ExtensionStore.isInside(URL(fileURLWithPath: "/tmp/ext/lib/util.js"), folders: folders))
        #expect(!ExtensionStore.isInside(URL(fileURLWithPath: "/tmp/ext/../secret.txt"), folders: folders))
        #expect(!ExtensionStore.isInside(URL(fileURLWithPath: "/tmp/extra/a.js"), folders: folders))
        #expect(!ExtensionStore.isInside(URL(fileURLWithPath: NSHomeDirectory() + "/.ssh/id_ed25519"), folders: folders))
        // A source from the web reads nothing from disk.
        let remote = InstalledSource(config: source.config, manifestURL: "gh:user/repo", codeURLs: ["https://esm.sh/gh/user/repo/a"],
                                     enabled: true, settings: [:])
        #expect(ExtensionStore.localFolders(of: remote).isEmpty)
    }

    @Test func aShiruExtensionLoadsAndAnswers() async throws {
        URLProtocol.registerClass(FixtureProtocol.self)
        defer { URLProtocol.unregisterClass(FixtureProtocol.self) }
        FixtureProtocol.requests = []

        let dir = try Self.writeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ExtensionStore(file: nil)
        #expect(try await store.add(dir.path) == 1)
        let source = try #require(store.sources.first)
        #expect(source.config.name == "Fixture")
        #expect(source.effectiveSettings["prefix"] == .string("def"))

        let media = makeMedia(id: 130003)
        let query = TorrentQuery(anilistId: media.id, media: media, titles: ["Bocchi the Rock!"], episode: 5,
                                 episodeCount: 12, resolution: "1080")
        let results = try await ExtensionRuntime.shared.query(source, kind: .single, query)
        #expect(results.count == 2)
        #expect(results[0].hash == String(repeating: "a", count: 40))
        #expect(results[0].type == "best")
        #expect(results[1].type == nil)
        #expect(results[1].seeders == 8)
        #expect(results[0].date == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(results.allSatisfy { $0.sourceId == "fixture" })

        let request = try #require(FixtureProtocol.requests.first)
        #expect(request.url?.query?.contains("defBocchi") == true)
        #expect(request.value(forHTTPHeaderField: "X-Test") == "1")

        await #expect(throws: (any Error).self) {
            _ = try await ExtensionRuntime.shared.query(source, kind: .batch, query)
        }
        ExtensionRuntime.shared.unload(source.id)
    }
}
