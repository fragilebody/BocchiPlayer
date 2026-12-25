//
//  StoredPaths.swift
//  BocchiPlayer
//
//  How the paths of videos are written down. iOS gives the app's folder another path when the app is updated or
//  installed again, so there what is inside is noted from that folder on. With the old paths, the clean-up at
//  launch would take kept episodes for leftovers and delete them.
//

import Foundation

nonisolated struct StoredPaths: Sendable {
    /// The app's folder. Nil: every path is written as it is.
    var home: String?

    #if os(iOS)
    static let app = StoredPaths(home: NSHomeDirectory())
    #else
    static let app = StoredPaths(home: nil)
    #endif

    private static let mark = "~/"

    func stored(_ path: String) -> String {
        inHome(path).map { Self.mark + $0 } ?? path
    }

    func path(_ stored: String) -> String {
        guard let home else { return stored }
        if stored.hasPrefix(Self.mark) { return home + "/" + stored.dropFirst(Self.mark.count) }
        #if os(iOS)
        // Versions of December 2026 had the downloads in Caches, with whole paths (`prepareDownloads`).
        if let old = stored.range(of: "/Library/Caches/\(Bundle.main.bundleIdentifier ?? "")/Torrents/") {
            return BocchiConstants.Torrent.defaultDownloadFolder.path + "/" + stored[old.upperBound...]
        }
        #endif
        return stored
    }

    /// `path` as the app's own folder writes it: the system also gives paths in it that begin with "/private".
    func current(_ path: String) -> String {
        guard let home else { return path }
        return inHome(path).map { $0.isEmpty ? home : home + "/" + $0 } ?? path
    }

    /// The part of `path` after the app's folder. Nil outside of it.
    private func inHome(_ path: String) -> String? {
        guard let home else { return nil }
        let folder = Self.withoutPrivate(home), path = Self.withoutPrivate(path)
        if path == folder { return "" }
        return path.hasPrefix(folder + "/") ? String(path.dropFirst(folder.count + 1)) : nil
    }

    private static func withoutPrivate(_ path: String) -> Substring {
        path.hasPrefix("/private/var/") ? path.dropFirst("/private".count) : path[...]
    }

    #if os(iOS)
    /// Before the torrents are restored: the download folder is there and stays out of the device's backups.
    static func prepareDownloads() {
        var folder = BocchiConstants.Torrent.defaultDownloadFolder
        let files = FileManager.default
        let old = BocchiConstants.Torrent.folder(in: .cachesDirectory, "Torrents")
        if !files.fileExists(atPath: folder.path) {
            try? files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Those of versions of December 2026. They stay in the app's folder, so nothing is copied.
            if files.fileExists(atPath: old.path) { try? files.moveItem(at: old, to: folder) }
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }
    #endif
}
