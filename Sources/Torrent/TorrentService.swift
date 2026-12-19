//
//  TorrentService.swift
//  BocchiPlayer
//
//  The app's one torrent session, and how a torrent's file becomes something the player can play.
//

import Foundation
import os
import KitaCore
import TorrentKit
import AetherEngine

nonisolated final class TorrentService: @unchecked Sendable {
    static let shared = TorrentService()

    let engine: TorrentEngine
    private let state: OSAllocatedUnfairLock<URL>

    init(settings: TorrentSettings = TorrentSettings(), folder: URL = BocchiConstants.Torrent.defaultDownloadFolder) {
        var settings = settings
        if settings.extraTrackers.isEmpty { settings.extraTrackers = TrackerScraper.defaultTrackers }
        engine = TorrentEngine(settings: settings)
        state = OSAllocatedUnfairLock(initialState: folder)
    }

    /// Where new torrents are saved.
    var downloadFolder: URL {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    /// Adds a torrent (or finds the one already added) and waits for its file list.
    func open(_ source: TorrentSource) async throws -> TorrentHandle {
        let handle = try engine.add(source, savePath: downloadFolder)
        try await handle.waitForMetadata(timeout: BocchiConstants.Torrent.metadataTimeout)
        return handle
    }

    /// Development: `BOCCHI_FORCE_STREAM=1` plays even a finished file through the torrent reader,
    /// the way an episode still downloading plays, so the streaming path can be checked offline.
    static var forcesStreaming: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["BOCCHI_FORCE_STREAM"] != nil
        #else
        false
        #endif
    }

    /// The torrent's video files, largest first.
    static func videoFiles(in files: [TorrentFile]) -> [TorrentFile] {
        files.filter { BocchiConstants.Torrent.videoExtensions.contains(($0.path as NSString).pathExtension.lowercased()) }
            .sorted { $0.size > $1.size }
    }

    /// Plays `file` of `handle`: from disk when it is all there, otherwise streamed piece by piece.
    /// - Parameter downloadOthers: Keep downloading the torrent's other files too (a batch kept on disk).
    func playbackSource(for handle: TorrentHandle, file: TorrentFile, downloadOthers: Bool = false) throws -> PlaybackSource {
        let url = handle.url(of: file)
        let sourceId = "\(handle.infoHash):\(file.index)"
        if file.progress >= 1, FileManager.default.fileExists(atPath: url.path), !Self.forcesStreaming {
            return PlaybackSource(url: url, method: .directPlay, sourceId: sourceId)
        }
        if downloadOthers {
            handle.setPriority(.top, forFile: file.index)
        } else {
            handle.selectOnly(fileIndex: file.index)
        }
        handle.resume()
        // Open once here so a bad index fails now rather than inside the player.
        _ = try handle.openStream(fileIndex: file.index)
        let input = CustomMediaInput(formatHint: CustomMediaInput.formatHint(forExtension: url.pathExtension)) {
            if let stream = try? handle.openStream(fileIndex: file.index) {
                return TorrentIOReader(stream: stream)
            }
            return EmptyIOReader()
        }
        Log.playback.notice("Streaming \(file.name, privacy: .public) from \(handle.infoHash, privacy: .public)")
        return PlaybackSource(url: url, method: .directPlay, sourceId: sourceId, input: input)
    }
}

/// Reads nothing: what a source becomes when its torrent went away between two opens.
nonisolated final class EmptyIOReader: IOReader, @unchecked Sendable {
    func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 { -1 }
    func seek(offset: Int64, whence: Int32) -> Int64 { -1 }
    func close() {}
}
