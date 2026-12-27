//
//  SyncEngine.swift
//  BocchiPlayer
//
//  Brings this device and the server level: takes what the others changed, merges it with what is here, and
//  sends what is different. What changed here is found by comparing with what the server had, so nothing has to
//  say that it changed, and nothing is missed while there is no network.
//

import CryptoKit
import Foundation
import os
import KitaCore

/// Something that is the same on all of the user's devices, in records of its own. A record's bytes must depend
/// on nothing but what it says: they are compared.
@MainActor
protocol SyncedData: AnyObject {
    /// What its records' names begin with.
    var prefixes: [String] { get }
    /// All there is here, by name.
    func contents() -> [String: Data]
    /// Merges what the server has into what is here. Both devices must come to the same, whichever is first.
    /// - Parameter isFirst: This device was just paired: nothing it has may be removed.
    /// - Returns: What came in, written as this version of the app would. One that can't be read is left out.
    func merge(_ incoming: [String: Data], isFirst: Bool) -> [String: Data]
}

@MainActor
final class SyncEngine {
    /// What the server had when it was last asked.
    nonisolated struct State: Codable, Equatable {
        struct Known: Codable, Equatable {
            var seq: Int
            /// Of the record as this version of the app writes it, or one of a newer app would be sent back
            /// and forth for ever.
            var hash: String
        }

        var since = 0
        var known: [String: Known] = [:]
    }

    private(set) var state: State
    private let keys: DeviceKeys
    private let server: any SyncServer
    private let data: [any SyncedData]
    private let save: (State) -> Void

    /// Of a request to the server, which takes 100 changes and 1 MB.
    private nonisolated static let most = (changes: 100, characters: 700_000)

    init(keys: DeviceKeys, server: any SyncServer, state: State, data: [any SyncedData], save: @escaping (State) -> Void) {
        self.keys = keys
        self.server = server
        self.state = state
        self.data = data
        self.save = save
    }

    func sync() async throws {
        let isFirst = state == State()
        var fresh: [SyncRecord] = [], since = state.since, more = true
        while more {
            let page = try await server.changes(since: since)
            fresh += page.records
            since = page.seq
            more = page.more
        }
        await take(fresh, isFirst: isFirst)
        state.since = since
        save(state)

        // Another device may save the same record in between: then it is merged, and sent once more.
        for _ in 0..<4 {
            let changes = differing()
            if changes.isEmpty { return }
            for part in try await Self.sealed(changes, keys) {
                let answer = try await server.save(part.map(\.change))
                for (name, hash, change) in part {
                    if let seq = answer.saved[change.id] { state.known[name] = .init(seq: seq, hash: hash) }
                }
                await take(answer.newer, isFirst: false)
                save(state)
            }
        }
        Log.network.error("Devices: changes keep crossing; the rest goes next time")
    }

    private func take(_ records: [SyncRecord], isFirst: Bool) async {
        guard !records.isEmpty || isFirst else { return }
        let opened = await Self.opened(records, keys)
        for one in data {
            let mine = opened.filter { record in one.prefixes.contains(where: record.key.hasPrefix) }
            guard !mine.isEmpty else { continue }
            let read = one.merge(mine.mapValues(\.content), isFirst: isFirst)
            for (name, content) in read { state.known[name] = .init(seq: mine[name]!.seq, hash: Self.hash(content)) }
        }
    }

    private func differing() -> [(name: String, content: Data, base: Int)] {
        data.flatMap { $0.contents() }.compactMap { name, content in
            let known = state.known[name]
            return known?.hash == Self.hash(content) ? nil : (name, content, known?.seq ?? 0)
        }.sorted { $0.name < $1.name }
    }

    nonisolated private static func hash(_ content: Data) -> String {
        SHA256.hash(data: content).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// In parts the server takes.
    @concurrent private static func sealed(_ changes: [(name: String, content: Data, base: Int)],
                                           _ keys: DeviceKeys) async throws -> [[(name: String, hash: String, change: SyncChange)]] {
        var parts: [[(name: String, hash: String, change: SyncChange)]] = [], size = 0
        for (name, content, base) in changes {
            let change = SyncChange(id: keys.id(of: name), base: base, data: try keys.seal(content, name: name))
            if parts.isEmpty || parts[parts.count - 1].count >= most.changes || size + change.data.count > most.characters {
                parts.append([])
                size = 0
            }
            size += change.data.count
            parts[parts.count - 1].append((name, hash(content), change))
        }
        return parts
    }

    @concurrent private static func opened(_ records: [SyncRecord], _ keys: DeviceKeys) async -> [String: (content: Data, seq: Int)] {
        var out: [String: (content: Data, seq: Int)] = [:]
        for record in records {
            do {
                let (name, content) = try keys.open(record.data, id: record.id)
                out[name] = (content, record.seq)
            } catch {
                Log.network.error("Devices: a record couldn't be opened")
            }
        }
        return out
    }
}

nonisolated enum SyncCoding {
    /// The same bytes for the same content.
    static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data()
    }

    static func decode<Value: Decodable>(_ data: Data, as type: Value.Type = Value.self) -> Value? {
        try? JSONDecoder().decode(type, from: data)
    }
}
