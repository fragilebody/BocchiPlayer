//
//  DeviceSyncTests.swift
//  BocchiPlayerTests
//
//  Devices with a history and sources of their own, and the server between them: whatever order they sync in,
//  all end up with the same.
//

import CryptoKit
import Foundation
import Testing
import KitaCore
@testable import BocchiPlayer

/// As `server/src/sync.ts`.
private actor FakeServer: SyncServer {
    private(set) var records: [String: SyncRecord] = [:]
    private var seq = 0
    private(set) var saves = 0
    var isDown = false
    /// Runs before a save, as if another device was faster.
    private var meanwhile: (@Sendable () async throws -> Void)?

    func setDown(_ down: Bool) { isDown = down }
    func onNextSave(_ run: @escaping @Sendable () async throws -> Void) { meanwhile = run }

    func start() {}
    func changes(since: Int) throws -> SyncPage {
        if isDown { throw SyncError.server(503) }
        return SyncPage(records: records.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq }, seq: seq, more: false)
    }
    func save(_ changes: [SyncChange]) async throws -> SyncSaved {
        if let run = meanwhile {
            meanwhile = nil
            try await run()
        }
        if isDown { throw SyncError.server(503) }
        saves += 1
        var out = SyncSaved(saved: [:], newer: [])
        for change in changes {
            seq += 1
            if let there = records[change.id], there.seq != change.base { out.newer.append(there); continue }
            records[change.id] = SyncRecord(id: change.id, seq: seq, data: change.data)
            out.saved[change.id] = seq
        }
        return out
    }
    func deleteAll() { records = [:] }
    func offer(_ sealed: String, at address: String) {}
}

@MainActor
private final class TestDevice {
    let history = WatchHistory(url: nil)
    let store = ExtensionStore(file: nil)
    let providers = StreamProviderStore(folder: nil)
    let settings: BocchiSettings
    let sources: SyncedSources
    let engine: SyncEngine
    private let suite = "device-sync-\(UUID().uuidString)"
    var unreachable: Set<String> = []
    private(set) var fetched: [String] = []

    init(_ server: FakeServer, _ keys: DeviceKeys, before: (ExtensionStore) -> Void = { _ in }) {
        let defaults = UserDefaults(suiteName: suite)!
        settings = BocchiSettings(defaults: defaults)
        before(store)
        var fetch: (SyncedSources.Note) throws -> Void = { _ in }
        sources = SyncedSources(store: store, providers: providers, settings: settings, state: .init(), save: { _ in }, fetch: { try fetch($0) })
        engine = SyncEngine(keys: keys, server: server, state: .init(), data: [SyncedHistory(history: history) {}, sources], save: { _ in })
        fetch = { [unowned self] note in
            if unreachable.contains(note.id) { throw URLError(.cannotConnectToHost) }
            fetched.append(note.id)
            store.install(note.id, from: note.address)
        }
    }

    deinit { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

    func sync() async throws {
        try await engine.sync()
        sources.fetchWaiting()
        await sources.fetched()
    }
}

private extension ExtensionStore {
    func install(_ id: String, from address: String = "https://example.com/index.json") {
        insertForTesting(InstalledSource(config: SourceConfig(id: id, name: id.capitalized, version: "1", main: .init(["x.js"])),
                                         manifestURL: address, codeURLs: [], enabled: true, settings: [:]))
    }
}

@MainActor
@Suite struct DeviceSyncTests {
    private let server = FakeServer(), keys = DeviceKeys.random()
    private let day = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func entry(_ position: Double, played: Bool = false, at: Double, viewed: Double? = nil, hidden: Bool = false,
                       changed: Double? = nil) -> WatchHistory.Entry {
        .init(positionSeconds: position, durationSeconds: 1400, isPlayed: played, updatedAt: day + at,
              viewing: .init(at: viewed.map { day + $0 }, isHidden: hidden), changedAt: changed.map { day + $0 })
    }

    // MARK: - Keys

    @Test func recordsOpenOnlyWithTheKeyAndUnderTheirOwnName() throws {
        let content = Data("where it was left off".utf8), sealed = try keys.seal(content, name: "history/al:1:2"), id = keys.id(of: "history/al:1:2")
        let opened = try keys.open(sealed, id: id)
        #expect(opened.name == "history/al:1:2" && opened.content == content)
        #expect(throws: (any Error).self) { try keys.open(sealed, id: keys.id(of: "history/al:1:3")) }
        #expect(throws: (any Error).self) { try DeviceKeys.random().open(sealed, id: id) }
        #expect(!id.contains("al") && id.count == 64 && keys.token.count == 64)
    }

    @Test func aCodeCarriesNoKeyAndNoLinkIsOne() throws {
        let code = PairingCode(), offer = PairingCode.Offer(secret: keys.secret, from: "Mac")
        #expect(try PairingCode("  \(code.text)\n")?.open(code.seal(offer)) == offer)
        #expect(throws: (any Error).self) { try PairingCode().open(code.seal(offer)) }
        #expect(!code.text.contains(code.address))
        for other in ["", "https://example.com", "bocchiplayer://\(code.text)", String(code.text.dropLast()), code.text + "00", code.text.dropLast() + "x"] {
            #expect(PairingCode(String(other)) == nil)
        }
        #expect(URL(string: code.text)?.scheme == nil)
    }

    // MARK: - Merging

    @Test func mergingIsTheSameFromBothSidesAndAgain() {
        let all = [entry(100, at: 0), entry(500, at: 10, viewed: 10), entry(0, played: true, at: 10, viewed: 10), entry(0, at: 5, viewed: 5, changed: 20),
                   entry(500, at: 10, viewed: 10, hidden: true), entry(700, at: 30, viewed: 30), .init(positionSeconds: 0, durationSeconds: 0, isPlayed: false, updatedAt: day + 25)]
        for a in all {
            for b in all {
                let ab = a.merged(with: b)
                #expect(ab == b.merged(with: a) && ab.merged(with: b) == ab && ab.merged(with: a) == ab)
                for c in all { #expect(ab.merged(with: c) == a.merged(with: b.merged(with: c))) }
            }
        }
    }

    @Test func theLatestPositionCountsAndRemovedStaysRemovedUntilPlayedAgain() {
        #expect(entry(900, at: 10).merged(with: entry(100, at: 20)).positionSeconds == 100)
        // Cleared later, which doesn't move `updatedAt`.
        #expect(entry(0, at: 5, changed: 30).merged(with: entry(400, at: 20)).positionSeconds == 0)
        #expect(entry(400, at: 10, viewed: 10).merged(with: entry(400, at: 10, viewed: 10, hidden: true)).viewing?.isHidden == true)
        let again = entry(400, at: 10, viewed: 10, hidden: true).merged(with: entry(600, at: 40, viewed: 40))
        #expect(again.viewing == .init(at: day + 40, isHidden: false) && again.positionSeconds == 600)
    }

    // MARK: - History

    @Test func anEpisodeGoesOnOnTheOtherDevice() async throws {
        let mac = TestDevice(server, keys), phone = TestDevice(server, keys)
        mac.history.record("al:1:2", position: 400, duration: 1400)
        phone.history.record("al:7:1", position: 90, duration: 1400)
        try await mac.sync(); try await phone.sync(); try await mac.sync()
        #expect(phone.history.entry("al:1:2")?.positionSeconds == 400 && mac.history.entry("al:7:1")?.positionSeconds == 90)
        phone.history.record("al:1:2", position: 800, duration: 1400)
        try await phone.sync(); try await mac.sync()
        #expect(mac.history.entry("al:1:2")?.positionSeconds == 800)
        #expect(mac.history.all == phone.history.all)
    }

    @Test func nothingIsSentWhenNothingChanged() async throws {
        let mac = TestDevice(server, keys), phone = TestDevice(server, keys)
        mac.history.record("al:1:2", position: 400, duration: 1400)
        mac.store.install("one")
        for _ in 0..<2 { try await mac.sync(); try await phone.sync() }
        let saves = await server.saves
        for _ in 0..<3 { try await mac.sync(); try await phone.sync() }
        #expect(await server.saves == saves)
    }

    @Test func aPhoneThatWasOfflineDoesNotOverwriteWhatIsNewer() async throws {
        let mac = TestDevice(server, keys), phone = TestDevice(server, keys)
        #expect(phone.history.merge(["al:1:2": entry(100, at: 0, viewed: 0), "al:1:3": entry(50, at: 100, viewed: 100)]))
        #expect(mac.history.merge(["al:1:2": entry(900, at: 50, viewed: 50), "al:1:3": entry(20, at: 60, viewed: 60)]))
        await server.setDown(true)
        await #expect(throws: SyncError.self) { try await phone.sync() }
        await server.setDown(false)
        try await mac.sync(); try await phone.sync(); try await mac.sync()
        for device in [mac, phone] {
            #expect(device.history.entry("al:1:2")?.positionSeconds == 900 && device.history.entry("al:1:3")?.positionSeconds == 50)
        }
    }

    @Test func changesThatCrossAreMerged() async throws {
        let mac = TestDevice(server, keys), phone = TestDevice(server, keys)
        #expect(mac.history.merge(["al:1:2": entry(300, at: 10, viewed: 10)]))
        #expect(phone.history.merge(["al:1:2": entry(600, at: 20, viewed: 5)]))
        await server.onNextSave { try await phone.engine.sync() }
        try await mac.sync(); try await phone.sync()
        #expect(mac.history.all == phone.history.all)
        #expect(mac.history.entry("al:1:2") == entry(600, at: 20, viewed: 10))
    }

    @Test func clearedUndoneAndHiddenReachTheOthers() async throws {
        let mac = TestDevice(server, keys), phone = TestDevice(server, keys)
        mac.history.record("al:1:1", position: 300, duration: 1400)
        mac.history.record("al:1:2", position: 400, duration: 1400)
        try await mac.sync(); try await phone.sync()
        mac.history.clearPosition("al:1:1")
        mac.history.hideViewings(["al:1:2"])
        try await mac.sync(); try await phone.sync()
        #expect(phone.history.entry("al:1:1")?.positionSeconds == 0)
        #expect(phone.history.viewings.map(\.id) == ["al:1:1"])

        // Marked, sent, and undone: the mark must not come back from the other device. Then redone.
        let before = mac.history.entries(of: 2)
        mac.history.setPlayed(true, "al:2:1")
        let after = mac.history.entries(of: 2)
        try await mac.sync(); try await phone.sync()
        #expect(phone.history.entry("al:2:1")?.isPlayed == true)
        mac.history.replace(after, with: before)
        #expect(mac.history.entry("al:2:1") == nil)
        try await mac.sync(); try await phone.sync(); try await mac.sync()
        #expect(mac.history.entry("al:2:1") == nil && phone.history.entry("al:2:1") == nil)
        mac.history.replace(before, with: after)
        try await mac.sync(); try await phone.sync()
        #expect(mac.history.entry("al:2:1")?.isPlayed == true && phone.history.entry("al:2:1")?.isPlayed == true)
    }

    @Test func whatOnlyThisDeviceHasIsNotSent() async throws {
        let mac = TestDevice(server, keys)
        mac.history.record(LocalFileID(path: "/Users/me/private.mkv").id, position: 100, duration: 1400)
        mac.store.install("mine", from: "/Users/me/source/index.json")
        try await mac.sync()
        #expect(await server.records.isEmpty)
    }

    @Test func syncedChangesDoNotCountAsTheUsers() {
        let history = WatchHistory(url: nil), calls = Counter()
        history.onChange { calls.add() }
        #expect(history.merge(["al:1:2": entry(300, at: 10)]))
        #expect(!history.merge(["al:1:2": entry(300, at: 10)]))
        #expect(calls.count == 0)
        history.setPlayed(true, "al:1:2")
        #expect(calls.count == 1)
    }

    // MARK: - Sources

    @Test func sourcesAndHowTheyAreSetUpFollow() async throws {
        let mac = TestDevice(server, keys), phone = TestDevice(server, keys)
        mac.store.install("one"); mac.store.install("two")
        mac.store.setSetting(.string("secret"), key: "password", for: "one")
        mac.store.setEnabled(false, "two")
        mac.settings.torrentSourceOrder = ["two", "one"]
        try await mac.sync(); try await phone.sync()
        #expect(Set(phone.store.sources.map(\.id)) == ["one", "two"] && phone.settings.torrentSourceOrder == ["two", "one"])
        #expect(phone.store.sources.first { $0.id == "one" }?.settings == ["password": .string("secret")])
        #expect(phone.store.sources.first { $0.id == "two" }?.enabled == false)
        #expect(await !server.records.values.contains { $0.data.contains("secret") })

        phone.store.remove("one")
        try await phone.sync(); try await mac.sync()
        #expect(mac.store.sources.map(\.id) == ["two"])
        // And added again.
        mac.store.install("one")
        try await mac.sync(); try await phone.sync()
        #expect(Set(phone.store.sources.map(\.id)) == ["one", "two"])
    }

    @Test func pairingOnlyAdds() async throws {
        let mac = TestDevice(server, keys) { $0.install("one"); $0.install("both") }
        mac.store.setEnabled(false, "both")
        try await mac.sync()
        // Removed there before the phone came.
        mac.store.remove("one")
        try await mac.sync()
        let phone = TestDevice(server, keys) { $0.install("one"); $0.install("both"); $0.install("mine") }
        try await phone.sync(); try await mac.sync()
        for device in [mac, phone] { #expect(Set(device.store.sources.map(\.id)) == ["one", "both", "mine"]) }
        #expect(phone.store.sources.first { $0.id == "both" }?.enabled == false)
    }

    @Test func aSourceThatCannotBeFetchedIsNotTakenForRemoved() async throws {
        let mac = TestDevice(server, keys), phone = TestDevice(server, keys)
        phone.unreachable = ["one"]
        mac.store.install("one")
        try await mac.sync(); try await phone.sync(); try await phone.sync(); try await mac.sync()
        #expect(mac.store.sources.map(\.id) == ["one"] && phone.sources.waitingNames == ["One"])
        phone.unreachable = []
        try await phone.sync()
        #expect(phone.store.sources.map(\.id) == ["one"] && phone.sources.waitingNames.isEmpty && phone.fetched == ["one"])
    }

    @Test func theSameSourceFromTwoAddressesSettles() async throws {
        let mac = TestDevice(server, keys) { $0.install("one", from: "https://a.example/index.json") }
        let phone = TestDevice(server, keys) { $0.install("one", from: "https://b.example/index.json") }
        for _ in 0..<3 { try await mac.sync(); try await phone.sync() }
        let saves = await server.saves
        for _ in 0..<3 { try await mac.sync(); try await phone.sync() }
        #expect(await server.saves == saves)
    }

    // MARK: - The list

    @Test func devicesKnowEachOtherUntilOneLeaves() async throws {
        func device(_ id: String) -> (SyncedDevices, SyncEngine) {
            let devices = SyncedDevices(own: .init(id: id, name: id, kind: .mac, seen: day), others: [:]) {}
            return (devices, SyncEngine(keys: keys, server: server, state: .init(), data: [devices], save: { _ in }))
        }
        let (a, aEngine) = device("a"), (b, bEngine) = device("b")
        try await aEngine.sync(); try await bEngine.sync(); try await aEngine.sync()
        #expect(a.others.keys.sorted() == ["b"] && b.others.keys.sorted() == ["a"])
        b.leave()
        try await bEngine.sync(); try await aEngine.sync()
        #expect(a.others.isEmpty)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}
