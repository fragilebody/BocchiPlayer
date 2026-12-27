//
//  MacFile.swift
//  BocchiPlayer
//
//  A file on the user's Mac, as this device has it. The player reads a file in several places at once: what
//  plays, the subtitles a minute ahead of that, the seek bar's previews. They share what was fetched, so that
//  everything comes over the network once. It is kept in a temporary file, up to a limit.
//

import Darwin
import Foundation
import os
import KitaCore

nonisolated final class MacFile: @unchecked Sendable {
    /// Opens a connection to where the file is.
    typealias Connect = @Sendable () -> DeviceConnection

    /// Someone reading it, and how far ahead of them it is fetched.
    private struct Place {
        var position: Int64 = 0
        var ahead: Int64
        /// What plays goes before the others.
        var isMain: Bool
        var isWaiting = false
    }

    private enum Block: UInt8 { case missing, asked, here }
    private struct Run { var first: Int, count: Int }

    let file: SharedFile
    private let connect: Connect
    /// Whether the Mac gives nothing to what plays, for a while now.
    private let onTrouble: @Sendable (Bool) -> Void
    /// How much is kept.
    private let limit: Int

    /// Guards everything below it, and wakes a waiting `read`.
    private let condition = NSCondition()
    private var places: [UUID: Place] = [:]
    private var blocks: [Block]
    /// Those that are here, the oldest first.
    private var kept: [Int] = []
    private var store: Int32 = -1
    private var workers: [(task: Task<Void, Never>, waker: AsyncStream<Void>.Continuation)] = []
    private var lastAnswer = Date()
    private var isTrouble = false
    private var fetched: Int64 = 0, drops = 0

    private static let block = 256 << 10
    /// Asked for at once: little when someone waits for it, so that it is there soon.
    private static let hurried = 2, usual = 8
    /// What plays has this much before the others get their turn.
    private static let enough: Int64 = 16 << 20
    /// Kept behind each reader, which steps back a little now and then.
    private static let behind: Int64 = 8 << 20
    /// An answer that takes longer isn't coming: the network changed, or the Mac fell asleep.
    private static let answerLimit: Duration = .seconds(8)
    static let troubleAfter: TimeInterval = 5

    init(_ file: SharedFile, limit: Int = MacFile.usualLimit, onTrouble: @escaping @Sendable (Bool) -> Void = { _ in },
         connect: @escaping Connect) {
        self.file = file
        self.limit = limit
        self.onTrouble = onTrouble
        self.connect = connect
        blocks = Array(repeating: .missing, count: Int((file.size + Int64(Self.block) - 1) / Int64(Self.block)))
    }

    deinit {
        stopWorkers()
        if store >= 0 { Darwin.close(store) }
    }

    /// Half a gigabyte, less on a device that is nearly full.
    static var usualLimit: Int {
        let free = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        return max(min(512 << 20, (free ?? 0) / 4), 64 << 20)
    }

    /// Bytes that came over the network.
    var fetchedBytes: Int64 { condition.withLock { fetched } }

    // MARK: - Readers

    func open(_ reader: UUID, ahead: Int64, isMain: Bool) {
        condition.withLock {
            places[reader] = Place(ahead: ahead, isMain: isMain)
            guard workers.isEmpty else { return }
            lastAnswer = Date()
            // One can fetch ahead while the other gets what someone waits for.
            workers = (0..<2).map { _ in makeWorker() }
        }
    }

    func close(_ reader: UUID) {
        let summary: String? = condition.withLock {
            guard let place = places.removeValue(forKey: reader) else { return nil }
            condition.broadcast()
            if places.isEmpty { stopWorkers() }
            return place.isMain ? "\(fetched >> 20) MB fetched, \(drops) dropped connections" : nil
        }
        if let summary { Log.playback.notice("From the Mac: \(summary, privacy: .public)") }
    }

    /// Wakes the reads that wait, so that they see they were cancelled.
    func wake() { condition.withLock { condition.broadcast() } }

    /// Waits for the bytes at `position`.
    /// - Parameters:
    ///   - patience: How long the Mac may give nothing before this fails. Nil waits for it to come back.
    ///   - isCancelled: Asked under the lock.
    /// - Returns: How many there are, 0 at the end, -1 when it failed or was cancelled.
    func read(_ reader: UUID, at position: Int64, into buffer: UnsafeMutablePointer<UInt8>, size: Int, patience: TimeInterval?,
              isCancelled: () -> Bool) -> Int {
        condition.lock()
        defer {
            places[reader]?.isWaiting = false
            condition.unlock()
        }
        let began = Date()
        while true {
            guard places[reader] != nil, !isCancelled() else { return -1 }
            guard position < file.size else { return 0 }
            places[reader]?.position = position
            let index = Int(position / Int64(Self.block))
            if blocks[index] == .here {
                let count = min(Int64(size), Int64(index + 1) * Int64(Self.block) - position, file.size - position)
                wakeWorkers()
                let got = pread(store, buffer, Int(count), off_t(position))
                return got > 0 ? got : -1
            }
            places[reader]?.isWaiting = true
            wakeWorkers()
            let silent = Date().timeIntervalSince(max(began, lastAnswer))
            if let patience, silent > patience { return -1 }
            if silent > Self.troubleAfter, places[reader]?.isMain == true, !isTrouble {
                isTrouble = true
                onTrouble(true)
            }
            condition.wait(until: Date(timeIntervalSinceNow: 1))
        }
    }

    // MARK: - Fetching

    /// Under the lock, as the next few.
    private func wakeWorkers() { workers.forEach { $0.waker.yield() } }

    private func stopWorkers() {
        workers.forEach {
            $0.task.cancel()
            $0.waker.finish()
        }
        workers = []
    }

    private func makeWorker() -> (task: Task<Void, Never>, waker: AsyncStream<Void>.Continuation) {
        let (wake, waker) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = file.id, connect = connect
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            var link: DeviceConnection?
            defer { link?.close() }
            var wakes = wake.makeAsyncIterator()
            while !Task.isCancelled {
                guard let run = self?.take() else {
                    // Everything is as far ahead as it should be.
                    guard await wakes.next() != nil else { return }
                    continue
                }
                do {
                    let isNew = link == nil, open = link ?? connect()
                    link = open
                    let limit = Task {
                        try await Task.sleep(for: Self.answerLimit)
                        open.close()
                    }
                    defer { limit.cancel() }
                    if isNew { try await open.open() }
                    let data = try await open.read(id, at: Int64(run.first) * Int64(Self.block), run.count * Self.block)
                    try self?.keep(data, run)
                } catch {
                    link?.close()
                    link = nil
                    self?.giveBack(run)
                    if Task.isCancelled { return }
                    Log.network.info("From the Mac: \(String(describing: error), privacy: .public)")
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        return (task, waker)
    }

    /// What to ask for next, by who needs it most.
    private func take() -> Run? {
        condition.withLock {
            let main = places.values.filter(\.isMain), others = places.values.filter { !$0.isMain }
            func waited(_ places: [Place]) -> Run? {
                places.lazy.filter(\.isWaiting).compactMap { self.missing($0.position, 1, Self.hurried) }.first
            }
            func ahead(_ places: [Place], atMost most: Int64 = .max) -> Run? {
                places.lazy.compactMap { self.missing($0.position, min($0.ahead, most), Self.usual) }.first
            }
            let run = waited(main) ?? ahead(main, atMost: Self.enough) ?? waited(others) ?? ahead(main) ?? ahead(others)
            guard let run else { return nil }
            for index in run.first..<run.first + run.count { blocks[index] = .asked }
            return run
        }
    }

    /// The first missing blocks from `position` on.
    private func missing(_ position: Int64, _ length: Int64, _ most: Int) -> Run? {
        guard position < file.size else { return nil }
        let last = Int(min(position + length - 1, file.size - 1) / Int64(Self.block))
        guard let first = (Int(position / Int64(Self.block))...last).first(where: { blocks[$0] == .missing }) else { return nil }
        let count = blocks[first...].prefix(most).prefix { $0 == .missing }.count
        return Run(first: first, count: count)
    }

    private func keep(_ data: Data, _ run: Run) throws {
        let start = Int64(run.first) * Int64(Self.block)
        guard Int64(data.count) == min(Int64(run.count * Self.block), file.size - start) else {
            throw DeviceLink.Refused(problem: "not as long as it was")
        }
        // Nobody reads these blocks yet, so writing them needn't hold the others up.
        let store = try condition.withLock { try openStore() }
        try data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let wrote = pwrite(store, bytes.baseAddress! + done, bytes.count - done, off_t(start) + off_t(done))
                guard wrote > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                done += wrote
            }
        }
        condition.withLock {
            for index in run.first..<run.first + run.count {
                blocks[index] = .here
                kept.append(index)
            }
            fetched += Int64(data.count)
            lastAnswer = Date()
            if isTrouble {
                isTrouble = false
                onTrouble(false)
            }
            makeRoom()
            condition.broadcast()
        }
    }

    private func giveBack(_ run: Run) {
        condition.withLock {
            drops += 1
            for index in run.first..<run.first + run.count { blocks[index] = .missing }
            wakeWorkers()
        }
    }

    /// Has no name on disk, so nothing is left of it whatever happens to the app.
    private func openStore() throws -> Int32 {
        if store >= 0 { return store }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("mac-\(UUID().uuidString)").path
        let opened = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard opened >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        unlink(path)
        store = opened
        return opened
    }

    /// Lets go of the oldest that nobody is near.
    private func makeRoom() {
        while kept.count * Self.block > limit {
            let near = places.values.map { place in
                Int(max(place.position - Self.behind, 0) / Int64(Self.block))...Int((place.position + place.ahead) / Int64(Self.block))
            }
            guard let index = kept.firstIndex(where: { block in !near.contains { $0.contains(block) } }) else { return }
            let block = kept.remove(at: index)
            blocks[block] = .missing
            var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(block) * off_t(Self.block), fp_length: off_t(Self.block))
            _ = fcntl(store, F_PUNCHHOLE, &hole)
        }
    }
}
