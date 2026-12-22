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

    init(folder: URL? = TorrentLibrary.defaultFolder) {
        self.folder = folder
        if let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("library.json")) {
            entries = (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
        }
        if let folder, let data = try? Data(contentsOf: folder.appendingPathComponent(Self.leftFilesName)) {
            leftFiles = (try? JSONDecoder().decode([String: LeftFile].self, from: data)) ?? [:]
        }
    }

    nonisolated static var defaultFolder: URL? {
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

    /// Notes the files a removed torrent left on disk.
    func leave(_ files: [String: LeftFile]) {
        guard !files.isEmpty else { return }
        leftFiles.merge(files) { _, new in new }
        saveLeftFiles()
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

    private func saveLeftFiles() {
        guard let folder else { return }
        let data = try? JSONEncoder().encode(leftFiles)
        try? data?.write(to: folder.appendingPathComponent(Self.leftFilesName), options: .atomic)
    }

    private func save() {
        guard let folder else { return }
        let data = try? JSONEncoder().encode(entries)
        try? data?.write(to: folder.appendingPathComponent("library.json"), options: .atomic)
    }
}
