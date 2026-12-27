//
//  MacCopies.swift
//  BocchiPlayer
//
//  Copies episodes from the user's Mac to this device, one after the other, to watch them without it. A copy
//  goes on where it was after the app was closed or the Mac was away.
//

import Foundation
import Observation
import os
import KitaCore
import TorrentKit

@MainActor @Observable
final class MacCopies {
    static let shared = MacCopies()

    struct Copy: Codable, Equatable, Identifiable {
        var file: SharedFile
        /// In `folder`. Nil until the Mac has said it.
        var name: String?
        var id: String { file.id }
    }

    /// What it asks of the rest of the app; tests answer for it.
    struct Surroundings {
        var downloads: () -> URL
        var library: TorrentLibrary
        /// The Mac's file as it is now, and how to get it. Nil while the Mac isn't there.
        var find: (SharedFile) -> (file: SharedFile, connect: @Sendable () -> DeviceConnection)?
        /// A copy is complete.
        var finished: (_ path: String, SharedFile) -> Void
        /// What may still be written to this device.
        var space: () -> Int64
        var failed: (String) -> Void
        /// Before trying again.
        var pause: Duration = .seconds(3)
    }

    private(set) var copies: [Copy] = []
    /// How much of each is here.
    private(set) var done: [String: Int64] = [:]
    /// None of them can go on: the Mac sleeps, is elsewhere, or no longer has them.
    private(set) var isWaiting = false
    /// Every second while copying, and when one begins or ends.
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private let around: Surroundings
    @ObservationIgnored private let stateFile: URL?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var fetching: (id: String, task: Task<Void, Error>)?
    /// The name of the one being fetched, once it has one.
    @ObservationIgnored private var fetchedName: String?
    /// Of the anime that aren't done: what was copied of them before.
    @ObservationIgnored private var finishedBytes: [Int: Int64] = [:]
    /// How often the Mac wouldn't give one that it lists.
    @ObservationIgnored private var refusals: [String: Int] = [:]
    @ObservationIgnored private var rate = 0
    @ObservationIgnored private var lastTold = (at: ContinuousClock.now, bytes: Int64(0))

    /// In the download folder, apart from the torrents: one with a file of the same name would write into the copy.
    nonisolated static let folderName = "From Mac"
    nonisolated static let partial = "part"
    /// Left free on the device.
    static let spareSpace: Int64 = 500 << 20
    /// Then a copy is given up, and the user told.
    private static let mostRefusals = 5

    init(stateFile: URL? = TorrentLibrary.defaultFolder?.appendingPathComponent("mac-copies.json"), surroundings: Surroundings? = nil) {
        self.stateFile = stateFile
        around = surroundings ?? .app
    }

    private var folder: URL { around.downloads().appendingPathComponent(Self.folderName, isDirectory: true) }

    /// At launch: goes on with what wasn't finished.
    func start() {
        guard copies.isEmpty, let stateFile, let data = try? Data(contentsOf: stateFile) else { return }
        do { copies = try JSONDecoder().decode([Copy].self, from: data) } catch {
            return Log.network.error("Couldn't read what is being copied: \(error.localizedDescription, privacy: .public)")
        }
        for copy in copies { done[copy.id] = copy.name.flatMap { Self.size(of: part($0)) } ?? 0 }
        goOn()
    }

    // MARK: - Asking

    func isCopying(mediaId: Int, episode: Int) -> Bool { copy(mediaId, episode) != nil }

    /// In whole percent. Nil when it isn't being copied.
    func percent(mediaId: Int, episode: Int) -> Int? {
        copy(mediaId, episode).map { Int(Double(done[$0.id] ?? 0) / Double(max($0.file.size, 1)) * 100) }
    }

    private func copy(_ mediaId: Int, _ episode: Int) -> Copy? {
        copies.first { $0.file.mediaId == mediaId && $0.file.episode == episode }
    }

    /// One for each anime, so that they show where downloads do.
    var rows: [TorrentManager.Row] {
        Dictionary(grouping: copies, by: \.file.mediaId).sorted { $0.key < $1.key }.map { mediaId, copies in
            let before = finishedBytes[mediaId] ?? 0
            let total = before + copies.reduce(0) { $0 + $1.file.size }, here = before + copies.reduce(0) { $0 + (done[$1.id] ?? 0) }
            let isCurrent = copies.contains { $0.id == fetching?.id }
            return TorrentManager.Row(hash: "mac-\(mediaId)", name: "From Your Mac",
                                      status: TorrentStatus(name: "", state: .downloading, progress: min(Double(here) / Double(max(total, 1)), 0.999),
                                                            downloadRate: isCurrent ? rate : 0, totalWanted: total),
                                      mediaId: mediaId, keep: true, savePath: folder, waitsFor: isWaiting ? .mac : nil)
        }
    }

    // MARK: - Beginning and ending

    /// - Returns: False when there is no room for them; the user is told.
    @discardableResult
    func copy(_ files: [SharedFile]) -> Bool {
        let new = files.filter { copy($0.mediaId, $0.episode) == nil }
        guard !new.isEmpty else { return true }
        let needed = (copies.map(\.file) + new).reduce(0) { $0 + $1.size - (done[$1.id] ?? 0) }
        let space = around.space()
        guard needed + Self.spareSpace <= space else {
            around.failed("There isn't enough space for this. It takes \(needed.formatted(.byteCount(style: .file))), and \(max(space - Self.spareSpace, 0).formatted(.byteCount(style: .file))) can be used.")
            return false
        }
        copies += new.map { Copy(file: $0) }
        save()
        goOn()
        return true
    }

    /// Ends copies, and deletes what there is of them.
    func stop(where isUnwanted: (SharedFile) -> Bool) {
        let ended = copies.filter { isUnwanted($0.file) }
        guard !ended.isEmpty else { return }
        copies.removeAll { ended.contains($0) }
        for copy in ended {
            if fetching?.id == copy.id { fetching?.task.cancel() }
            discard(copy)
        }
        save()
        tidy()
        if copies.isEmpty { isWaiting = false }
        onChange()
    }

    private func discard(_ copy: Copy) {
        done[copy.id] = nil
        refusals[copy.id] = nil
        guard let name = copy.name else { return }
        try? FileManager.default.removeItem(at: part(name))
        around.library.forgetLeftFiles([folder.appendingPathComponent(name).path])
    }

    /// Forgets what was finished of anime that have no more to copy.
    private func tidy() {
        let open = Set(copies.map(\.file.mediaId))
        finishedBytes = finishedBytes.filter { open.contains($0.key) }
    }

    private func save() {
        guard let stateFile else { return }
        do { try JSONEncoder().encode(copies).write(to: stateFile, options: .atomic) } catch {
            Log.network.error("Couldn't save what is being copied: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Copying

    /// A copy was asked for, or the Mac was heard of.
    func goOn() {
        guard work == nil, !copies.isEmpty else { return }
        refusals = [:]
        work = Task {
            while let next = next() {
                isWaiting = false
                await fetch(next.0, as: next.1, next.2)
            }
            work = nil
            isWaiting = !copies.isEmpty
            onChange()
        }
    }

    /// The first the Mac has. One it wouldn't give comes after the others.
    private func next() -> (Copy, SharedFile, @Sendable () -> DeviceConnection)? {
        copies.compactMap { copy in around.find(copy.file).map { (copy, $0.file, $0.connect) } }
            .min { (refusals[$0.0.id] ?? 0) < (refusals[$1.0.id] ?? 0) }
    }

    private func fetch(_ copy: Copy, as file: SharedFile, _ connect: @escaping @Sendable () -> DeviceConnection) async {
        let task = Task {
            let name = try await self.prepare(copy, file, connect)
            try await Self.fetch(file, to: self.part(name), connect) { bytes in Task { @MainActor in self.note(bytes, of: copy.id) } }
            try self.finish(copy.id, file, name)
        }
        fetching = (copy.id, task)
        fetchedName = copy.name
        (rate, lastTold) = (0, (.now, done[copy.id] ?? 0))
        onChange()
        let result = await task.result
        fetching = nil
        rate = 0
        // Ended by the user: what was written after that goes too.
        guard copies.contains(where: { $0.id == copy.id }) else {
            if case .failure = result, let name = fetchedName { try? FileManager.default.removeItem(at: part(name)) }
            return
        }
        switch result {
        case .success: break
        case .failure(let error as WriteError):
            Log.network.error("A copy failed: \(error.reason, privacy: .public)")
            stop { $0.id == copy.id }
            around.failed("The episode couldn't be copied: \(error.reason)")
        case .failure(let error as DeviceLink.Refused):
            let count = (refusals[copy.id] ?? 0) + 1
            Log.network.error("The Mac didn't give a copy: \(error.problem, privacy: .public)")
            guard count < Self.mostRefusals else {
                stop { $0.id == copy.id }
                return around.failed("Episode \(copy.file.episode) couldn't be copied: your Mac can't read its file.")
            }
            refusals[copy.id] = count
            // Once all of them were tried.
            if copies.allSatisfy({ (refusals[$0.id] ?? 0) >= count }) { try? await Task.sleep(for: around.pause) }
        case .failure(let error):
            Log.network.info("A copy stopped for now: \(String(describing: error), privacy: .public)")
            try? await Task.sleep(for: around.pause)
        }
    }

    /// Settles the name, and notes the file before there is a byte of it: the clean-up at launch deletes what
    /// nothing accounts for.
    private func prepare(_ copy: Copy, _ file: SharedFile, _ connect: @Sendable () -> DeviceConnection) async throws -> String {
        let name: String
        if let known = copy.name { name = known } else {
            let link = connect()
            defer { link.close() }
            let given = try await Self.limited(link) {
                try await link.open()
                return try await link.name(of: file.id)
            }
            name = free(Self.safeName(given, kind: file.kind))
        }
        guard let index = copies.firstIndex(where: { $0.id == copy.id }) else { throw CancellationError() }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { throw WriteError(error) }
        guard around.library.leave([folder.appendingPathComponent(name).path: .init(mediaId: file.mediaId, isComplete: false)]) else {
            throw WriteError(reason: "its place couldn't be saved.")
        }
        // Another file by now: what there is of the old one is no use.
        if copy.file.size != file.size || abs(copy.file.added.timeIntervalSince(file.added)) > 1 { try? FileManager.default.removeItem(at: part(name)) }
        copies[index].name = name
        fetchedName = name
        copies[index].file.size = file.size
        copies[index].file.added = file.added
        save()
        return name
    }

    private func finish(_ id: String, _ file: SharedFile, _ name: String) throws {
        // Ended at the last moment.
        guard copies.contains(where: { $0.id == id }) else { throw CancellationError() }
        let url = folder.appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: part(name), to: url) } catch { throw WriteError(error) }
        if !around.library.leave([url.path: .init(mediaId: file.mediaId, isComplete: true)]) {
            Log.network.error("A finished copy couldn't be noted")
        }
        copies.removeAll { $0.id == id }
        done[id] = nil
        refusals[id] = nil
        finishedBytes[file.mediaId, default: 0] += file.size
        tidy()
        save()
        Log.network.notice("Copied episode \(file.episode, privacy: .public) of \(file.mediaId, privacy: .public) from the Mac")
        around.finished(url.path, file)
        onChange()
    }

    private func note(_ bytes: Int64, of id: String) {
        guard fetching?.id == id, copies.contains(where: { $0.id == id }) else { return }
        done[id] = bytes
        let seconds = (ContinuousClock.now - lastTold.at) / .seconds(1)
        guard seconds >= 1 else { return }
        rate = Int(Double(max(bytes - lastTold.bytes, 0)) / seconds)
        lastTold = (.now, bytes)
        onChange()
    }

    /// Appends to `url` until it has all of it.
    @concurrent private nonisolated static func fetch(_ file: SharedFile, to url: URL, _ connect: @Sendable () -> DeviceConnection,
                                                      progress: @Sendable (Int64) -> Void) async throws {
        let handle: FileHandle
        var offset: Int64
        do {
            if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
            handle = try FileHandle(forWritingTo: url)
            offset = Int64(try handle.seekToEnd())
            if offset > file.size {
                try handle.truncate(atOffset: 0)
                offset = 0
            }
        } catch { throw WriteError(error) }
        defer { try? handle.close() }
        let link = connect()
        defer { link.close() }
        try await limited(link) { try await link.open() }
        progress(offset)
        while offset < file.size {
            try Task.checkCancellation()
            let start = offset, count = Int(min(2 << 20, file.size - offset))
            let bytes = try await limited(link) { try await link.read(file.id, at: start, count) }
            guard !bytes.isEmpty else { throw DeviceLink.Refused(problem: "shorter than it was") }
            do { try handle.write(contentsOf: bytes) } catch { throw WriteError(error) }
            offset += Int64(bytes.count)
            progress(offset)
        }
        do { try handle.synchronize() } catch { throw WriteError(error) }
    }

    /// A Mac that fell asleep says nothing more: the connection is closed then, which ends `action`.
    private nonisolated static func limited<Value: Sendable>(_ link: DeviceConnection, _ action: () async throws -> Value) async throws -> Value {
        let limit = Task.detached {
            try await Task.sleep(for: .seconds(20))
            link.close()
        }
        defer { limit.cancel() }
        return try await action()
    }

    /// This device is the reason, so trying again is no use.
    nonisolated struct WriteError: Error {
        var reason: String
        init(reason: String) { self.reason = reason }
        init(_ error: Error) { reason = error.localizedDescription }
    }

    // MARK: - Names

    private func part(_ name: String) -> URL { folder.appendingPathComponent(name).appendingPathExtension(Self.partial) }

    private nonisolated static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    /// Only a name, whatever was sent, and one the Library takes for a video.
    nonisolated static func safeName(_ given: String, kind: String) -> String {
        var name = String((given as NSString).lastPathComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != ":" })
        while name.hasPrefix(".") { name.removeFirst() }
        var stem = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension
        if !LibraryScanner.isVideo(name) { (stem, type) = (name, LibraryScanner.isVideo("a.\(kind)") ? kind : "mkv") }
        // A name may have 255 bytes, and gets a number and `partial`.
        while stem.utf8.count > 220 { stem.removeLast() }
        return (stem.isEmpty ? "Episode" : stem) + "." + type
    }

    /// `name`, with a number when there is one like it.
    private func free(_ name: String) -> String {
        let taken = Set(copies.compactMap(\.name))
        func isTaken(_ name: String) -> Bool {
            taken.contains(name) || [folder.appendingPathComponent(name), part(name)].contains { FileManager.default.fileExists(atPath: $0.path) }
        }
        guard isTaken(name) else { return name }
        let stem = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension
        return (2...).lazy.map { "\(stem) \($0).\(type)" }.first { !isTaken($0) }!
    }
}

extension MacCopies.Surroundings {
    static var app: Self {
        Self(downloads: { URL(fileURLWithPath: LibraryModel.shared.downloadFolder, isDirectory: true) },
             library: .shared,
             find: { MacLibrary.shared.access(to: $0) },
             finished: { path, file in LibraryModel.shared.adopt(path, .init(mediaId: file.mediaId, episode: file.episode), size: file.size) },
             space: {
                let home = URL(fileURLWithPath: NSHomeDirectory())
                return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? .max / 2
             },
             failed: { AppState.shared.errorMessage = $0 })
    }
}
