//
//  MacCopying.swift
//  BocchiPlayer (iOS)
//
//  "Copy from Mac" on episodes and anime.
//

import Foundation
import KitaCore

@MainActor
enum MacCopying {
    /// How much of an episode has been copied, in percent. Nil when it isn't being copied.
    static func percent(_ itemId: String) -> Int? {
        AnimeID(itemId).flatMap { MacCopies.shared.percent(mediaId: $0.mediaId, episode: $0.episode ?? 1) }
    }

    /// The episodes on the Mac that are neither here nor on their way.
    static func files(of media: ALMedia) -> [SharedFile] {
        MacLibrary.shared.sharedFiles(of: media.id).filter {
            !MacCopies.shared.isCopying(mediaId: media.id, episode: $0.episode)
                && LibraryModel.shared.files(for: AnimeID.episode(media.id, $0.episode).string).isEmpty
        }
    }

    static func start(_ files: [SharedFile]) {
        guard MacCopies.shared.copy(files) else { return }
        // Goes on with the app left, as Keep on Disk does.
        DownloadTask.shared.start()
    }

    static func stop(_ itemId: String) {
        guard let id = AnimeID(itemId) else { return }
        MacCopies.shared.stop { $0.mediaId == id.mediaId && $0.episode == (id.episode ?? 1) }
    }
}
