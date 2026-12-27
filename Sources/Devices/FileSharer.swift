//
//  FileSharer.swift
//  BocchiPlayer
//
//  Lets the user's other devices play this Mac's Library over their own network. They can list the episodes and
//  read them, and nothing else: they never learn a path, and there is nothing to change a file with.
//

import Combine
import CryptoKit
import Foundation
import Network
import os
import KitaCore

nonisolated final class FileSharer: @unchecked Sendable {
    private struct State {
        var files: [SharedFile] = []
        var places: [String: URL] = [:]
        var watchers: [UUID: AsyncStream<[SharedFile]>.Continuation] = [:]
        /// Of the user's devices.
        var connections: [UUID: DeviceConnection] = [:]
        /// Of whoever is on the network, until they have shown that they have the key. The oldest first.
        var opening: [(id: UUID, link: DeviceConnection)] = []
        var listener: NWListener?
        var isStopped = false
        var lastRead: Date?
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let keys: DeviceKeys
    private let name: String
    /// Why it can't be reached, nil once it can.
    private let changed: @Sendable (String?) -> Void
    private let openLimit: Duration
    /// Of the user's devices, and of those that aren't known yet.
    private static let most = 32

    /// - Parameter name: What the others look for (`DeviceKeys.linkName`): it says nothing to anyone else.
    init(keys: DeviceKeys, name: String, openLimit: Duration = .seconds(5), changed: @escaping @Sendable (String?) -> Void = { _ in }) {
        self.keys = keys
        self.name = name
        self.openLimit = openLimit
        self.changed = changed
    }

    /// When a file was last read, by any device.
    var lastRead: Date? { state.withLock { $0.lastRead } }
    /// Where it listens; tests connect to it.
    var port: NWEndpoint.Port? { state.withLockUnchecked { $0.listener?.port } }

    func start() {
        let listener: NWListener
        do { listener = try NWListener(using: DeviceLink.parameters(keys)) } catch {
            Log.network.error("Sharing: \(error.localizedDescription, privacy: .public)")
            return changed("The Library can't be shared: \(error.localizedDescription)")
        }
        listener.service = .init(name: name, type: DeviceLink.service)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready: self?.changed(nil)
            case .waiting(let error), .failed(let error):
                Log.network.error("Sharing: \(error.localizedDescription, privacy: .public)")
                self?.changed("The Library can't be reached by your devices at the moment.")
                guard case .failed = state else { return }
                listener?.cancel()
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, !self.state.withLock({ $0.isStopped }) else { return }
                    self.start()
                }
            default: break
            }
        }
        let goesOn = state.withLockUnchecked { state in
            guard !state.isStopped else { return false }
            state.listener = listener
            return true
        }
        if goesOn { listener.start(queue: DispatchQueue(label: "FileSharer")) }
    }

    func stop() {
        let (listener, connections, watchers) = state.withLockUnchecked { state in
            defer { state = State(isStopped: true) }
            return (state.listener, state.connections.values + state.opening.map(\.link), state.watchers.values.map { $0 })
        }
        listener?.cancel()
        connections.forEach { $0.close() }
        watchers.forEach { $0.finish() }
    }

    /// What there is to share now.
    func share(_ files: [(file: SharedFile, url: URL)]) {
        let watchers = state.withLockUnchecked { state in
            let fresh = files.map(\.file)
            state.places = Dictionary(files.map { ($0.file.id, $0.url) }, uniquingKeysWith: { a, _ in a })
            guard fresh != state.files else { return [AsyncStream<[SharedFile]>.Continuation]() }
            state.files = fresh
            return Array(state.watchers.values)
        }
        watchers.forEach { $0.yield(files.map(\.file)) }
    }

    private func accept(_ connection: NWConnection) {
        let link = DeviceConnection(connection), id = UUID()
        // Someone without the key may open many and say nothing. They must not keep the user's devices out, so the
        // one that has been silent for longest makes room.
        let (goesOn, dropped) = state.withLockUnchecked { state -> (Bool, DeviceConnection?) in
            guard !state.isStopped else { return (false, nil) }
            let dropped = state.opening.count < Self.most ? nil : state.opening.removeFirst().link
            state.opening.append((id, link))
            return (true, dropped)
        }
        dropped?.close()
        guard goesOn else { return connection.cancel() }
        Task.detached(priority: .userInitiated) { [weak self, openLimit] in
            do {
                let limit = Task {
                    try await Task.sleep(for: openLimit)
                    link.close()
                }
                defer { limit.cancel() }
                // Whoever hasn't the key doesn't get past this.
                try await link.open()
                limit.cancel()
                guard self?.welcome(link, id) == true else { throw DeviceLink.Refused(problem: "too many") }
                try await self?.serve(link)
            } catch {
                Log.network.info("Sharing: a connection ended: \(String(describing: error), privacy: .public)")
            }
            link.close()
            self?.state.withLockUnchecked { state in
                state.connections[id] = nil
                state.opening.removeAll { $0.id == id }
            }
        }
    }

    private func welcome(_ link: DeviceConnection, _ id: UUID) -> Bool {
        state.withLockUnchecked { state in
            state.opening.removeAll { $0.id == id }
            guard !state.isStopped, state.connections.count < Self.most else { return false }
            state.connections[id] = link
            return true
        }
    }

    private func serve(_ link: DeviceConnection) async throws {
        var open: (id: String, handle: FileHandle)?
        defer { try? open?.handle.close() }
        while true {
            let request = try await link.receive(DeviceLink.Request.self, most: DeviceLink.mostRequest)
            switch request.kind {
            case .watch:
                try await watch(link)
                return
            case .name:
                let url = request.file.flatMap { id in state.withLock { $0.places[id] } }
                try await link.send(url.map { DeviceLink.Reply(name: $0.lastPathComponent) } ?? DeviceLink.Reply(problem: "not shared"))
            case .read:
                guard let id = request.file, let offset = request.offset, let length = request.length,
                      offset >= 0, length > 0, length <= DeviceLink.mostBytes,
                      let url = state.withLock({ state -> URL? in
                          state.lastRead = Date()
                          return state.places[id]
                      }) else {
                    try await link.send(DeviceLink.Reply(problem: "not shared"))
                    continue
                }
                let bytes: Data
                do {
                    if open?.id != id {
                        try? open?.handle.close()
                        open = nil
                        open = (id, try FileHandle(forReadingFrom: url))
                    }
                    try open!.handle.seek(toOffset: UInt64(offset))
                    bytes = try open!.handle.read(upToCount: length) ?? Data()
                } catch {
                    // Moved, deleted, or its drive was pulled. The path stays here.
                    Log.network.error("Sharing: a file couldn't be read (\((error as NSError).code, privacy: .public))")
                    try await link.send(DeviceLink.Reply(problem: "not readable"))
                    continue
                }
                try await link.send(DeviceLink.Reply(bytes: bytes.count), bytes: bytes)
            }
        }
    }

    private func watch(_ link: DeviceConnection) async throws {
        let id = UUID(), (lists, continuation) = AsyncStream.makeStream(of: [SharedFile].self, bufferingPolicy: .bufferingNewest(1))
        state.withLockUnchecked { state in
            state.watchers[id] = continuation
            continuation.yield(state.files)
        }
        defer { state.withLockUnchecked { $0.watchers[id] = nil } }
        // The other one says nothing more: this ends when it goes.
        let end = Task {
            _ = try? await link.receive(1)
            continuation.finish()
        }
        defer { end.cancel() }
        for await files in lists { try await link.send(DeviceLink.Reply(files: files)) }
    }
}

nonisolated extension DeviceKeys {
    /// What a device is found under on the network.
    func linkName(of device: String) -> String { String(id(of: "link/\(device)").prefix(24)) }

    /// A file's id for the other devices: the same after a restart, and it doesn't tell its path.
    func fileID(_ path: String) -> String { String(id(of: "file/\(path)").prefix(32)) }
}
