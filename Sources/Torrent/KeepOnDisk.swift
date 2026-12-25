//
//  KeepOnDisk.swift
//  BocchiPlayer
//
//  "Keep on Disk" on an anime's page: pick a torrent (a batch when there is one), then download all
//  of it and keep it after quitting. It shows in the Library.
//

import Foundation
import KitaCore
import TorrentKit

@MainActor
enum KeepOnDisk {
    static func start(_ media: ALMedia) {
        let presenter = TorrentPickerPresenter.shared
        presenter.isSearching = true
        Task {
            defer { presenter.isSearching = false }
            do {
                let zip = await AnimeCatalog.shared.aniZip.data(anilistId: media.id, malId: media.idMal, needingIDs: true,
                                                                waitingAtMost: BocchiConstants.Cache.playbackDataWait)
                let search = try await SourceResolver.shared.search(media: media, episode: 1, zip: zip)
                // Batches are what this is for. They take longest, and go to the top as they come in.
                if !media.isMovie { search.batchesFirst = true }
                let picked = try await presenter.pick(media: media, episode: 1, search: search, autoplay: false)
                let magnet = TorrentRanker.magnet(for: picked, trackers: TrackerScraper.defaultTrackers)
                // For the file list; the rest waits for Wi-Fi.
                try await TorrentService.shared.askFirst?()
                let handle = try TorrentService.shared.add(.magnet(magnet))
                TorrentLibrary.shared.note(handle: handle, mediaId: media.id, title: picked.title, keep: true)
                SourceResolver.shared.rememberKept(handle: handle, magnet: magnet, result: picked, mediaId: media.id)
                handle.resume()
                TorrentManager.shared.startedKeeping?()
                try await handle.waitForMetadata()
                TorrentManager.shared.setKeep(true, handle.infoHash)
            } catch is CancellationError {
            } catch {
                AppState.shared.errorMessage = "Couldn't keep it on disk: \(error.localizedDescription)"
            }
        }
    }
}
