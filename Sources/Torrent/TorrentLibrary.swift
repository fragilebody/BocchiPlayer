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
        var id: String { hash }
    }

    @Published private(set) var entries: [String: Entry] = [:]
    private let folder: URL?

    init(folder: URL? = TorrentLibrary.defaultFolder) {
        self.folder = folder
        if let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("library.json")) {
            entries = (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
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

    /// Kept on disk: playing one of its files must not stop the others downloading.
    func isKept(_ hash: String) -> Bool { entries[hash]?.keep == true }

    func resumeDataURL(_ hash: String) -> URL? {
        folder?.appendingPathComponent("\(hash).resume")
    }

    private func save() {
        guard let folder else { return }
        let data = try? JSONEncoder().encode(entries)
        try? data?.write(to: folder.appendingPathComponent("library.json"), options: .atomic)
    }
}
