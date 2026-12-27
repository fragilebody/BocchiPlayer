//
//  BocchiCache.swift
//  BocchiPlayer
//
//  Everything kept while browsing, measured and cleared together for Settings: AniList's, ani.zip's,
//  TMDB's, Kitsu's and our server's answers, the pages made of them (`OfflineStore`), HTTP responses, and artwork. Changes
//  waiting to be sent to AniList stay. Watch history, the AniList sign-in, torrents and
//  the anime id list (needed for skip segments and TMDB) are not part of it.
//

import Foundation
import os
import KitaCore

nonisolated enum BocchiCache {
    /// Bytes on disk: show and episode data, and artwork.
    static func sizes() -> (metadata: Int, artwork: Int) {
        let folders = [AnimeCatalog.defaultFolder, AniZipClient.defaultFolder, TMDBClient.defaultFolder, KitsuClient.defaultFolder,
                       BackdropClient.defaultFolder].compactMap { $0 }
        let metadata = folders.reduce(0) { $0 + size(of: $1) } + URLCache.shared.currentDiskUsage
            + (OfflineStore.shared?.sizeOnDisk() ?? 0)
        return (metadata, ImageStore.shared.sizeOnDisk())
    }

    static func clear() async {
        AnimeCatalog.shared.clearCache()
        AniZipClient.shared.clearCache()
        TMDBClient.shared.clearCache()
        await KitsuClient.shared.clearCache()
        await BackdropClient.shared.clearCache()
        await TallPictures.shared.clearCache()
        HomeBannerPictures.forget()
        do {
            try await OfflineStore.shared?.clearCache()
        } catch {
            Log.offline.error("Could not clear the kept pages: \(error.localizedDescription, privacy: .public)")
        }
        URLCache.shared.removeAllCachedResponses()
        ImageStore.shared.removeAll(keepingPinned: true)
    }

    private static func size(of folder: URL) -> Int {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += values.totalFileAllocatedSize ?? 0
        }
        return total
    }
}
