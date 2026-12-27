//
//  DeviceFilesTests.swift
//  BocchiPlayerTests
//
//  The Mac's files on the user's other devices, over a real connection on this machine.
//

import AetherEngine
import Foundation
import Network
import os
import Testing
@testable import BocchiPlayer

@Suite(.serialized)
struct DeviceFilesTests {
    /// A sharer with one file of made-up bytes.
    final class Mac {
        let keys = DeviceKeys.random(), folder: URL, bytes: Data, sharer: FileSharer, file: SharedFile

        init(size: Int = 9_000_000) async throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("DeviceFiles-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var state: UInt64 = 42
            bytes = Data((0..<size).map { _ in
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return UInt8(truncatingIfNeeded: state >> 33)
            })
            let url = folder.appendingPathComponent("A private name.mkv")
            try bytes.write(to: url)
            file = SharedFile(id: keys.fileID(url.path), mediaId: 7, episode: 1, size: Int64(size), added: .now, quality: "1080p", kind: "mkv")
            sharer = FileSharer(keys: keys, name: "test-\(UUID().uuidString.prefix(8))")
            sharer.share([(file, url)])
            sharer.start()
            for _ in 0..<100 where (sharer.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        }

        deinit {
            sharer.stop()
            try? FileManager.default.removeItem(at: folder)
        }

        var endpoint: NWEndpoint { .hostPort(host: "127.0.0.1", port: sharer.port!) }
        func link() -> DeviceConnection { DeviceConnection(to: endpoint, keys) }
        func opened(limit: Int = 512 << 20, onTrouble: @escaping @Sendable (Bool) -> Void = { _ in },
                    connected: @escaping @Sendable (DeviceConnection) -> Void = { _ in }) -> MacFile {
            let (endpoint, keys) = (endpoint, keys)
            return MacFile(file, limit: limit, onTrouble: onTrouble) {
                let link = DeviceConnection(to: endpoint, keys)
                connected(link)
                return link
            }
        }
    }

    /// Off the main thread, as the player reads.
    @concurrent private func read(_ reader: IOReader, _ count: Int) async -> Data {
        var out = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while out.count < count {
            let got = reader.read(&buffer, size: Int32(min(buffer.count, count - out.count)))
            guard got > 0 else { break }
            out += buffer[0..<Int(got)]
        }
        return out
    }

    @Test func aPairedDeviceHearsWhatIsSharedAndOfChanges() async throws {
        let mac = try await Mac(size: 1000), link = mac.link()
        defer { link.close() }
        try await link.open()
        try await link.send(DeviceLink.Request(kind: .watch))
        #expect(try await link.receive(DeviceLink.Reply.self, most: 1 << 20).files == [mac.file])
        mac.sharer.share([])
        #expect(try await link.receive(DeviceLink.Reply.self, most: 1 << 20).files == [])
    }

    @Test func neitherNameNorPathIsSent() async throws {
        let mac = try await Mac(size: 1000)
        let sent = String(decoding: try JSONEncoder().encode(DeviceLink.Reply(files: [mac.file])), as: UTF8.self)
        #expect(!sent.contains("private") && !sent.contains(mac.folder.lastPathComponent))
    }

    @Test func aStrangerCannotConnect() async throws {
        let mac = try await Mac(size: 1000), link = DeviceConnection(to: mac.endpoint, DeviceKeys.random())
        await #expect(throws: (any Error).self) {
            try await link.open()
            try await link.send(DeviceLink.Request(kind: .watch))
            _ = try await link.receive(DeviceLink.Reply.self, most: 1 << 20)
        }
    }

    /// Without the key, someone on the network can still open connections and say nothing.
    @Test func silentStrangersDoNotKeepTheUsersDevicesOut() async throws {
        let mac = try await Mac(size: 1000)
        let strangers = (0..<80).map { _ in NWConnection(to: mac.endpoint, using: .tcp) }
        defer { strangers.forEach { $0.cancel() } }
        strangers.forEach { $0.start(queue: .global()) }
        for _ in 0..<200 where !strangers.allSatisfy({ $0.state == .ready }) { try await Task.sleep(for: .milliseconds(20)) }
        let link = mac.link()
        defer { link.close() }
        try await link.open()
        #expect(try await link.read(mac.file.id, at: 0, 100) == mac.bytes.prefix(100))
    }

    @Test func aSilentStrangerIsSentAway() async throws {
        let sharer = FileSharer(keys: .random(), name: "test-\(UUID().uuidString.prefix(8))", openLimit: .milliseconds(300))
        sharer.start()
        defer { sharer.stop() }
        for _ in 0..<100 where (sharer.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        let stranger = NWConnection(to: .hostPort(host: "127.0.0.1", port: try #require(sharer.port)), using: .tcp)
        defer { stranger.cancel() }
        let ended = OSAllocatedUnfairLock(initialState: false)
        stranger.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in ended.withLock { $0 = true } }
        stranger.start(queue: .global())
        for _ in 0..<100 where !ended.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ended.withLock { $0 })
    }

    /// The player may be closed while the Mac says nothing.
    @Test func aSilenceIsOverWithTheVideoItBelongsTo() {
        var silence = MacSilence()
        let first = UUID(), second = UUID()
        silence.begin(in: first)
        #expect(silence.stop(at: 300, in: first) && !silence.stop(at: 301, in: first))
        #expect(silence.stoppedAt == 300)
        // The next one has a short one of its own, and doesn't go back to where the first stood still.
        silence.begin(in: second)
        #expect(silence.end(of: second) == nil)
        silence.begin(in: second)
        #expect(!silence.stop(at: 301, in: first) && silence.stop(at: 900, in: second))
        #expect(silence.end(of: second) == 900 && silence.stoppedAt == nil)
    }

    @Test func onlySharedFilesCanBeRead() async throws {
        let mac = try await Mac(size: 1000), link = mac.link()
        defer { link.close() }
        try await link.open()
        #expect(try await link.read(mac.file.id, at: 990, 100) == mac.bytes.suffix(10))
        for wrong in ["/etc/hosts", mac.folder.appendingPathComponent("A private name.mkv").path, "../x", ""] {
            await #expect(throws: DeviceLink.Refused.self) { try await link.read(wrong, at: 0, 10) }
        }
        await #expect(throws: DeviceLink.Refused.self) { try await link.read(mac.file.id, at: -1, 10) }
        await #expect(throws: DeviceLink.Refused.self) { try await link.read(mac.file.id, at: 0, 1 << 30) }
        mac.sharer.share([])
        await #expect(throws: DeviceLink.Refused.self) { try await link.read(mac.file.id, at: 0, 10) }
    }

    @Test func theReaderGivesTheFilesBytes() async throws {
        let mac = try await Mac(), reader = MacFileReader(mac.opened())
        defer { reader.close() }
        #expect(reader.seek(offset: 0, whence: 0x10000) == Int64(mac.bytes.count))
        #expect(await read(reader, mac.bytes.count + 1) == mac.bytes)
        // Forward, back, and near the end, as a player opening an MKV does.
        for offset in [8_900_000, 100, 5_000_000, 4_999_000] {
            #expect(reader.seek(offset: Int64(offset), whence: SEEK_SET) == Int64(offset))
            #expect(await read(reader, 70_000) == mac.bytes[offset..<min(offset + 70_000, mac.bytes.count)])
        }
    }

    @Test func aDroppedConnectionIsPickedUpAgain() async throws {
        let mac = try await Mac(), links = OSAllocatedUnfairLock(uncheckedState: [DeviceConnection]())
        let reader = MacFileReader(mac.opened(connected: { link in links.withLockUnchecked { $0.append(link) } }))
        defer { reader.close() }
        #expect(await read(reader, 1_000_000) == mac.bytes.prefix(1_000_000))
        links.withLockUnchecked { $0 }.forEach { $0.close() }
        _ = reader.seek(offset: 0, whence: SEEK_SET)
        #expect(await read(reader, mac.bytes.count) == mac.bytes)
        _ = reader.seek(offset: 6_000_000, whence: SEEK_SET)
        #expect(await read(reader, 1000) == mac.bytes[6_000_000..<6_001_000])
    }

    /// The subtitles are read a minute ahead of what plays, with a reader of their own.
    @Test func whatOneReaderFetchedTheOthersHave() async throws {
        let mac = try await Mac(), file = mac.opened(), reader = MacFileReader(file)
        let other = try #require(reader.makeIndependentReader())
        defer { reader.close() }
        async let ahead = read(other, mac.bytes.count), playing = read(reader, mac.bytes.count)
        #expect(await ahead == mac.bytes)
        #expect(await playing == mac.bytes)
        other.close()
        _ = reader.seek(offset: 0, whence: SEEK_SET)
        #expect(await read(reader, mac.bytes.count) == mac.bytes)
        #expect(file.fetchedBytes == Int64(mac.bytes.count))
    }

    @Test func onlySoMuchIsKept() async throws {
        let mac = try await Mac(size: 40_000_000), file = mac.opened(limit: 4 << 20), reader = MacFileReader(file)
        defer { reader.close() }
        #expect(await read(reader, mac.bytes.count) == mac.bytes)
        #expect(file.fetchedBytes == Int64(mac.bytes.count))
        // The beginning was let go, and comes again.
        _ = reader.seek(offset: 0, whence: SEEK_SET)
        #expect(await read(reader, 1_000_000) == mac.bytes.prefix(1_000_000))
        #expect(file.fetchedBytes > Int64(mac.bytes.count))
    }

    @Test func whatPlaysWaitsForTheMacAndSaysSo() async throws {
        let mac = try await Mac(size: 200_000), said = OSAllocatedUnfairLock(initialState: [Bool]())
        // Nobody listens there at first.
        let isThere = OSAllocatedUnfairLock(initialState: false), endpoint = mac.endpoint, keys = mac.keys
        let file = MacFile(mac.file, limit: 1 << 20, onTrouble: { trouble in said.withLock { $0.append(trouble) } }) {
            DeviceConnection(to: isThere.withLock { $0 } ? endpoint : .hostPort(host: "127.0.0.1", port: 9), keys)
        }
        let reader = MacFileReader(file)
        defer { reader.close() }
        let waiting = Task { await read(reader, 1000) }
        try await Task.sleep(for: .seconds(MacFile.troubleAfter + 2))
        #expect(said.withLock { $0 } == [true])
        isThere.withLock { $0 = true }
        #expect(await waiting.value == mac.bytes.prefix(1000))
        #expect(said.withLock { $0 } == [true, false])
    }

    @Test func cancelWakesAWaitingReadOnly() async throws {
        let mac = try await Mac(size: 200_000)
        // Nobody listens there: the read waits.
        let keys = mac.keys, file = mac.file
        let reader = MacFileReader(MacFile(file, limit: 1 << 20) { DeviceConnection(to: .hostPort(host: "127.0.0.1", port: 9), keys) })
        defer { reader.close() }
        let waiting = Task { await read(reader, 1000) }
        try await Task.sleep(for: .milliseconds(300))
        let asked = Date()
        reader.cancel()
        #expect(await waiting.value.isEmpty)
        #expect(Date().timeIntervalSince(asked) < 2)
        // The reader itself is still good.
        #expect(reader.seek(offset: 5, whence: SEEK_SET) == 5)
    }

    @Test func namesOnTheNetworkSayNothing() {
        let keys = DeviceKeys.random(), name = keys.linkName(of: "Someone's Mac")
        #expect(name.count == 24 && name.allSatisfy(\.isHexDigit))
        #expect(name == keys.linkName(of: "Someone's Mac") && name != DeviceKeys.random().linkName(of: "Someone's Mac"))
    }
}
