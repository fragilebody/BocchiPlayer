//
//  TorrentLibrary.swift
//  BocchiPlayer
//
//  Which anime each torrent in the session was added for, kept across launches with the torrent's
//  resume data, so torrents come back after a relaunch and finished ones form the Library.
//

import Foundation
import Combine
import os
import KitaCore
import TorrentKit

@MainActor
final class TorrentLibrary: ObservableObject {
    static let shared = TorrentLibrary()

    struct Entry: Codable, Hashable, Identifiable {
        var hash: String
        var mediaId: Int?
        var title: String
        var added: Date
        /// Keep on disk: download every file and keep it after the app quits.
        var keep: Bool
        /// Paused by the user, so it stays paused after a relaunch. (Not set for one paused by a sharing limit.)
        var isPaused: Bool?
        /// Only the episode played on mobile data is selected. The others are again once there is Wi-Fi.
        var isNarrowed: Bool?
        var id: String { hash }
    }

    /// A file left on disk when its torrent was removed.
    struct LeftFile: Codable, Hashable {
        /// The anime it was downloaded for.
        var mediaId: Int?
        /// The torrent had all of it.
        var isComplete: Bool
    }

    @Published private(set) var entries: [String: Entry] = [:]
    /// By path. The clean-up at launch leaves these alone.
    @Published private(set) var leftFiles: [String: LeftFile] = [:]
    private let folder: URL?
    private let paths: StoredPaths
    /// What was remembered couldn't be read, now or at an earlier launch: files may be here that nothing
    /// accounts for anymore, so none may be deleted for that.
    private(set) var hasLostTrack = false

    init(folder: URL? = TorrentLibrary.defaultFolder, paths: StoredPaths = .app) {
        self.folder = folder
        self.paths = paths
        entries = read("library.json") ?? [:]
        let left: [String: LeftFile] = read(Self.leftFilesName) ?? [:]
        leftFiles = Dictionary(left.map { (paths.path($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    /// One that can't be read is set aside, as the next change writes a new one.
    private func read<Value: Decodable>(_ name: String) -> Value? {
        guard let file = folder?.appendingPathComponent(name) else { return nil }
        let aside = file.appendingPathExtension("unreadable")
        if FileManager.default.fileExists(atPath: aside.path) { hasLostTrack = true }
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
        } catch {
            Log.playback.error("Could not read \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            hasLostTrack = true
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: file, to: aside)
            return nil
        }
    }

    nonisolated static var defaultFolder: URL? {
        #if DEBUG
        if let folder = DebugLibrary.folder?.appendingPathComponent("Torrents", isDirectory: true) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        #endif
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
            .appendingPathComponent("Torrents", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func note(handle: TorrentHandle, mediaId: Int?, title: String, keep: Bool = false) {
        var entry = entries[handle.infoHash] ?? Entry(hash: handle.infoHash, mediaId: mediaId, title: title, added: Date(), keep: keep)
        entry.mediaId = mediaId ?? entry.mediaId
        entry.keep = entry.keep || keep
        entries[handle.infoHash] = entry
        save()
    }

    func forget(_ hash: String) {
        entries[hash] = nil
        if let folder { try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(hash).resume")) }
        save()
    }

    func setKeep(_ keep: Bool, _ hash: String) {
        entries[hash]?.keep = keep
        save()
    }

    func setPaused(_ paused: Bool, _ hash: String) {
        guard let entry = entries[hash], (entry.isPaused ?? false) != paused else { return }
        entries[hash]?.isPaused = paused ? true : nil
        save()
    }

    func setNarrowed(_ narrowed: Bool, _ hash: String) {
        guard let entry = entries[hash], (entry.isNarrowed ?? false) != narrowed else { return }
        entries[hash]?.isNarrowed = narrowed ? true : nil
        save()
    }

    /// Notes the files a removed torrent leaves on disk.
    /// - Returns: False when that couldn't be written down: the clean-up at launch would delete them.
    func leave(_ files: [String: LeftFile]) -> Bool {
        guard !files.isEmpty else { return true }
        let before = leftFiles
        leftFiles.merge(files) { _, new in new }
        guard saveLeftFiles() else {
            leftFiles = before
            return false
        }
        return true
    }

    /// The files at `paths` are gone.
    func forgetLeftFiles(_ paths: some Sequence<String>) {
        let before = leftFiles.count
        for path in paths { leftFiles[path] = nil }
        if leftFiles.count != before { saveLeftFiles() }
    }

    /// Kept on disk: playing one of its files must not stop the others downloading.
    func isKept(_ hash: String) -> Bool { entries[hash]?.keep == true }

    func resumeDataURL(_ hash: String) -> URL? {
        folder?.appendingPathComponent("\(hash).resume")
    }

    private static let leftFilesName = "left-files.json"

    @discardableResult
    private func saveLeftFiles() -> Bool {
        write(Dictionary(leftFiles.map { (paths.stored($0.key), $0.value) }, uniquingKeysWith: { a, _ in a }), Self.leftFilesName)
    }

    private func save() { write(entries, "library.json") }

    @discardableResult
    private func write(_ value: some Encodable, _ name: String) -> Bool {
        guard let folder else { return true }
        do {
            try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
            return true
        } catch {
            Log.playback.error("Could not write \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
