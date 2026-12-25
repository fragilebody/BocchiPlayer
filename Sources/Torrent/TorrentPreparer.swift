//
//  TorrentPreparer.swift
//  BocchiPlayer
//
//  Joins the swarm of a torrent that will probably be played: the best one while the picker counts down,
//  and the next episode's near the end of the one playing. It only connects and gets the file list, so
//  nothing is downloaded or written to disk for a torrent nobody chose. Playing then starts at once.
//
//  In the last seconds of the countdown its peers are also told that we want data (`setIsAboutToPlay`): a
//  busy one takes 10 to 20 seconds to give us an upload slot. Never for the next episode, as the slot would
//  be kept from others for minutes.
//
//  One torrent at a time. Until it is chosen it is not one of the user's: `TorrentService.torrents`, and
//  with it the Torrents page, the sharing limits and what is kept for the next launch, leave it out.
//

import Foundation
import os
import KitaCore
import TorrentKit

@MainActor
final class TorrentPreparer {
    static let shared = TorrentPreparer()

    private let service: TorrentService
    /// The items it was prepared between, when it is for the next episode: the one playing and the next.
    private var isForNext: (playing: String, next: String)?

    init(service: TorrentService = .shared) {
        self.service = service
    }

    /// Joins the swarm of `result`, and leaves the one prepared before.
    /// - Parameter items: For the next episode: the item playing and the next one.
    func prepare(_ result: TorrentResult, between items: (playing: String, next: String)? = nil) {
        let magnet = TorrentRanker.magnet(for: result, trackers: TrackerScraper.defaultTrackers)
        let hash = TorrentRanker.infoHash(of: result)
        if service.preparedHash == hash {
            isForNext = items
            return
        }
        drop()
        // Not before the user agreed to mobile data: nobody has chosen this one.
        guard service.askFirst == nil else { return }
        // One the session has already is being taken care of.
        guard service.engine.torrent(infoHash: hash) == nil else { return }
        service.preparedHash = hash
        do {
            _ = try service.engine.prepare(magnet: magnet, savePath: service.downloadFolder)
            isForNext = items
            Log.playback.notice("Preparing \(result.title, privacy: .public): peers and file list only")
        } catch {
            service.preparedHash = nil
            Log.playback.error("Could not prepare a torrent: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Whether the picker's torrent plays in a few seconds, unless the user steps in.
    func setIsAboutToPlay(_ isAboutToPlay: Bool) {
        guard isForNext == nil, let hash = service.preparedHash else { return }
        service.engine.torrent(infoHash: hash)?.setEarlyInterest(isAboutToPlay)
    }

    /// `result` was chosen: if it was prepared it goes on as the user's, otherwise what was is left.
    func take(_ result: TorrentResult) {
        let hash = TorrentRanker.infoHash(of: result)
        guard service.preparedHash == hash else { return drop() }
        if let handle = service.engine.torrent(infoHash: hash) {
            Log.playback.notice("Chosen after preparing it: \(handle.status.peers) peers, \(handle.readyPeers) of them ready to send")
        }
        service.preparedHash = nil
        isForNext = nil
    }

    /// `result` was chosen, but nobody waits for it any more.
    func leave(_ result: TorrentResult) {
        if service.preparedHash == TorrentRanker.infoHash(of: result) { drop() }
    }

    /// Leaves the swarm. The torrent wrote nothing, but another may have files of the same name there.
    func drop() {
        isForNext = nil
        guard let hash = service.preparedHash else { return }
        if let handle = service.engine.torrent(infoHash: hash) { service.engine.remove(handle, deleteFiles: false) }
        // After it is gone, or it would pass for one of the user's.
        service.preparedHash = nil
    }

    /// Leaves the next episode's when it turns out not to be next.
    /// - Parameters:
    ///   - current: The item playing or about to.
    ///   - isPlaying: Its file or stream is known.
    func check(current: String?, isPlaying: Bool) {
        guard let isForNext else { return }
        // Also once the next episode plays, from something else then.
        if current == isForNext.playing || (current == isForNext.next && !isPlaying) { return }
        drop()
    }
}

/// Finds the next episode's torrent while the last minutes of an episode play.
@MainActor
final class NextEpisodeFinder {
    static let shared = NextEpisodeFinder()

    /// How long before the end.
    nonisolated static let lead: TimeInterval = 180

    /// The episodes looked at already, found or not.
    private var done: String?
    private var search: Task<Void, Never>?

    /// Called every second.
    /// - Parameter isComplete: The file playing is all on disk, so that this takes nothing from it.
    func check(isComplete: Bool) {
        let playback = PlaybackManager.shared, player = AetherPlayer.shared
        guard isComplete, let current = playback.currentItem, player.playbackState == .playing,
              Self.isDue(position: player.currentTime, duration: player.duration),
              playback.queue.current?.id == current.id, playback.queue.hasNext else { return }
        let next = playback.queue.items[playback.queue.index + 1]
        guard done != next.id, let id = AnimeID(next.id), DownloadManager.shared.localSource(for: next.id, isOffline: false) == nil else { return }
        done = next.id
        search?.cancel()
        search = Task {
            do {
                let media = try await AnimeCatalog.shared.media(id.mediaId)
                let episode = id.episode ?? 1
                guard !StreamResolver.shared.wantsStream(mediaId: media.id, episode: episode),
                      let best = try await SourceResolver.shared.searchAhead(media: media, episode: episode),
                      playback.currentItem?.id == current.id else { return }
                TorrentPreparer.shared.prepare(best, between: (current.id, next.id))
            } catch {
                // Playing it asks again, and says what is wrong.
                Log.playback.notice("Nothing prepared for the next episode: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated static func isDue(position: Double, duration: Double) -> Bool {
        duration > lead && position > 0 && duration - position <= lead
    }
}
