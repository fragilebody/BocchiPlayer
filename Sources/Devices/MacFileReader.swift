//
//  MacFileReader.swift
//  BocchiPlayer
//
//  Feeds the player a file that is on the user's Mac: it asks for the bytes ahead of where the player reads, and
//  goes on where it was when the connection drops for a moment.
//

import AetherEngine
import Foundation
import Network
import os
import KitaCore

final class MacFileReader: IOReader, @unchecked Sendable {
    /// Opens a connection to where the file is.
    typealias Connect = @Sendable () -> DeviceConnection

    private let file: SharedFile
    private let ahead: Int64
    private let patience: TimeInterval
    private let connect: Connect

    /// Guards everything below it, and wakes a waiting `read`.
    private let condition = NSCondition()
    private var position: Int64 = 0
    /// Bytes from `start` to `end`, one after the other.
    private var chunks: [(offset: Int64, data: Data)] = []
    private var start: Int64 = 0, end: Int64 = 0
    /// Goes up when the player jumps: what was asked for before is no use.
    private var generation = 0
    private var interrupts = 0
    private var isClosed = false, hasFailed = false
    private var pump: Task<Void, Never>?
    private let wake: AsyncStream<Void>, waker: AsyncStream<Void>.Continuation
    private var stats = (bytes: Int64(0), jumps: 0, drops: 0, longest: 0.0)

    private static let seekSize: Int32 = 0x10000, seekForce: Int32 = 0x20000
    /// Kept behind the player, which steps back a little now and then.
    private static let behind: Int64 = 4 << 20
    /// The first question after a jump is small, so that its answer is there soon.
    private static let first = 256 << 10, most = 2 << 20

    /// - Parameters:
    ///   - ahead: How much is fetched before the player asks.
    ///   - patience: How long a dropped connection is tried again before reading fails.
    init(file: SharedFile, ahead: Int64 = 48 << 20, patience: TimeInterval = 20, connect: @escaping Connect) {
        self.file = file
        self.ahead = ahead
        self.patience = patience
        self.connect = connect
        (wake, waker) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        pump?.cancel()
        waker.finish()
    }

    // MARK: - For the player

    func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 {
        guard let buffer, size > 0 else { return 0 }
        condition.lock()
        defer { condition.unlock() }
        let interrupts = interrupts
        var waited: Date?
        while true {
            guard !isClosed, !hasFailed, self.interrupts == interrupts else { return -1 }
            guard position < file.size else { return 0 }
            if let chunk = chunks.last(where: { $0.offset <= position }), position < chunk.offset + Int64(chunk.data.count) {
                let from = Int(position - chunk.offset), count = min(Int(size), chunk.data.count - from)
                chunk.data.withUnsafeBytes { bytes in
                    buffer.update(from: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + from, count: count)
                }
                position += Int64(count)
                while chunks.count > 1, chunks[0].offset + Int64(chunks[0].data.count) < position - Self.behind {
                    start += Int64(chunks.removeFirst().data.count)
                }
                if let waited { stats.longest = max(stats.longest, Date().timeIntervalSince(waited)) }
                waker.yield()
                return Int32(count)
            }
            if position < start || position > end {
                chunks = []
                (start, end) = (position, position)
                generation += 1
                stats.jumps += 1
            }
            startPump()
            waker.yield()
            waited = waited ?? Date()
            condition.wait()
        }
    }

    func seek(offset: Int64, whence: Int32) -> Int64 {
        let mode = whence & ~Self.seekForce
        if mode == Self.seekSize { return file.size }
        return condition.withLock {
            let base: Int64
            switch mode {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = position
            case SEEK_END: base = file.size
            default: return -1
            }
            guard base + offset >= 0 else { return -1 }
            position = base + offset
            return position
        }
    }

    func close() {
        let stats = condition.withLock {
            isClosed = true
            chunks = []
            condition.broadcast()
            return self.stats
        }
        pump?.cancel()
        waker.finish()
        Log.playback.notice("""
            From the Mac: \(stats.bytes >> 20, privacy: .public) MB read, \(stats.jumps, privacy: .public) jumps, \
            \(stats.drops, privacy: .public) dropped connections, longest wait \(Int(stats.longest * 1000), privacy: .public) ms
            """)
    }

    func cancel() {
        condition.withLock {
            interrupts += 1
            condition.broadcast()
        }
    }

    /// For the seek bar's previews: what plays goes first.
    func makeIndependentReader() -> IOReader? { MacFileReader(file: file, ahead: 2 << 20, patience: 5, connect: connect) }

    var discImageProbeEnabled: Bool { false }

    // MARK: - Fetching

    /// Under the lock.
    private func startPump() {
        guard pump == nil else { return }
        pump = Task.detached(priority: .userInitiated) { [weak self, wake, connect, patience] in
            var link: DeviceConnection?, failing: Date?
            defer { link?.close() }
            var wakes = wake.makeAsyncIterator()
            while !Task.isCancelled {
                guard let next = self?.next() else {
                    // As far ahead as it should be, or this reader is gone.
                    guard self != nil, await wakes.next() != nil else { return }
                    continue
                }
                do {
                    if link == nil {
                        let fresh = connect()
                        try await fresh.open()
                        link = fresh
                    }
                    let data = try await link!.read(next.file, at: next.offset, next.length)
                    guard !data.isEmpty else { throw DeviceLink.Refused(problem: "shorter than it was") }
                    failing = nil
                    self?.take(data, next)
                } catch {
                    link?.close()
                    link = nil
                    if Task.isCancelled { return }
                    let since = failing ?? Date()
                    failing = since
                    if error is DeviceLink.Refused || Date().timeIntervalSince(since) > patience {
                        Log.playback.error("From the Mac: gave up: \(String(describing: error), privacy: .public)")
                        self?.fail()
                        return
                    }
                    self?.dropped()
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
    }

    private struct Piece { var file: String, offset: Int64, length: Int, generation: Int }

    private func next() -> Piece? {
        condition.withLock {
            guard !isClosed, end < file.size, end < position + ahead else { return nil }
            let length = min(Int64(chunks.isEmpty ? Self.first : Self.most), file.size - end)
            return Piece(file: file.id, offset: end, length: Int(length), generation: generation)
        }
    }

    private func take(_ data: Data, _ piece: Piece) {
        condition.withLock {
            stats.bytes += Int64(data.count)
            guard piece.generation == generation, !isClosed else { return }
            chunks.append((piece.offset, data))
            end += Int64(data.count)
            condition.broadcast()
        }
    }

    private func dropped() { condition.withLock { stats.drops += 1 } }

    private func fail() {
        condition.withLock {
            hasFailed = true
            condition.broadcast()
        }
    }
}
