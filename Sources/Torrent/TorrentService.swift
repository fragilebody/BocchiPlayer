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
    /// Starts with the user's settings: one started with others would open its port twice.
    static let shared = TorrentService(settings: BocchiSettings.torrentSettings, folder: launchFolder,
                                       memoryFile: TorrentSessionMemory.defaultFile)

    private static var launchFolder: URL {
        #if DEBUG
        // `BOCCHI_LIBRARY`: what is streamed stays with that library, too.
        if let folder = DebugLibrary.downloads { return folder }
        #endif
        return BocchiSettings.downloadFolder
    }

    let engine: TorrentEngine
    private struct State {
        var folder: URL
        var preparedHash: String?
        var openedHash: String?
        var askFirst: Permission?
    }
    /// Throws when the user says no.
    typealias Permission = @MainActor @Sendable () async throws -> Void
    private let state: OSAllocatedUnfairLock<State>
    private let memoryFile: URL?
    /// Of the last session. Its port is used while Settings leave the port to the system.
    private let last: TorrentSessionMemory
    private let started = ContinuousClock.now

    /// - Parameter memoryFile: Where the session's state is kept between launches (nil: it isn't).
    init(settings: TorrentSettings = TorrentSettings(), folder: URL = BocchiConstants.Torrent.defaultDownloadFolder, memoryFile: URL? = nil) {
        self.memoryFile = memoryFile
        last = TorrentSessionMemory(contentsOf: memoryFile)
        engine = TorrentEngine(settings: Self.complete(settings, port: last.port), dhtState: last.dhtState)
        state = OSAllocatedUnfairLock(initialState: State(folder: folder))
    }

    private static func complete(_ settings: TorrentSettings, port: UInt16?) -> TorrentSettings {
        var settings = settings
        if settings.extraTrackers.isEmpty { settings.extraTrackers = TrackerScraper.defaultTrackers }
        // If it is taken now, libtorrent goes on to the next free one.
        if settings.listenPort == 0, let port { settings.listenPort = Int(port) }
        return settings
    }

    func apply(_ settings: TorrentSettings) {
        engine.apply(Self.complete(settings, port: last.port))
    }

    /// Keeps what the next launch needs to find peers quickly. Waits for the session: not for the main thread.
    func remember() {
        guard let memoryFile else { return }
        let port = engine.listenPort
        // In its first minute the DHT is still finding out which of its nodes are there.
        let isSettled = ContinuousClock.now - started > .seconds(60)
        TorrentSessionMemory(port: port > 0 ? port : nil,
                             dhtState: isSettled ? engine.dhtState : last.dhtState ?? engine.dhtState).write(to: memoryFile)
    }

    /// Where new torrents are saved.
    var downloadFolder: URL {
        get { state.withLock { $0.folder } }
        set { state.withLock { $0.folder = newValue } }
    }

    /// The torrent joined before it is chosen (`TorrentPreparer`).
    var preparedHash: String? {
        get { state.withLock { $0.preparedHash } }
        set { state.withLock { $0.preparedHash = newValue } }
    }

    /// The torrent being opened to be played, which may still be waiting for its file list. Nil from when another
    /// video is chosen until its torrent is.
    var openedHash: String? {
        get { state.withLock { $0.openedHash } }
        set { state.withLock { $0.openedHash = newValue } }
    }

    /// Set while a torrent may only use the network once the user was asked: the iPhone on mobile data.
    var askFirst: Permission? {
        get { state.withLock { $0.askFirst } }
        set { state.withLock { $0.askFirst = newValue } }
    }

    /// The user's torrents: all but the one that is only prepared.
    var torrents: [TorrentHandle] {
        let prepared = preparedHash
        return engine.torrents.filter { $0.infoHash != prepared }
    }

    /// Adds a torrent for the user, or finds the one already added.
    func add(_ source: TorrentSource) throws -> TorrentHandle {
        let handle = try engine.add(source, savePath: downloadFolder)
        adopt(handle)
        return handle
    }

    /// One that was only prepared is the user's once it is added, opened or played, whatever for. It would be
    /// removed as not wanted otherwise.
    private func adopt(_ handle: TorrentHandle) {
        state.withLock { if $0.preparedHash == handle.infoHash { $0.preparedHash = nil } }
    }

    /// Adds a torrent (or finds the one already added) and waits for its file list.
    func open(_ source: TorrentSource) async throws -> TorrentHandle {
        try await askFirst?()
        try Task.checkCancellation()
        let handle = try add(source)
        openedHash = handle.infoHash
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
    /// - Parameters:
    ///   - downloadOthers: Keep downloading the torrent's other files too (a batch kept on disk).
    ///   - startSeconds: Where the player will start: that part is fetched first.
    func playbackSource(for handle: TorrentHandle, file: TorrentFile, downloadOthers: Bool = false,
                        startSeconds: Double = 0) async throws -> PlaybackSource {
        adopt(handle)
        let url = handle.url(of: file)
        let sourceId = "\(handle.infoHash):\(file.index)"
        if file.progress >= 1, FileManager.default.fileExists(atPath: url.path), !Self.forcesStreaming {
            return PlaybackSource(url: url, method: .directPlay, sourceId: sourceId)
        }
        try await askFirst?()
        try Task.checkCancellation()
        openedHash = handle.infoHash
        if downloadOthers, handle.selectsNothing {
            // Prepared before it was chosen, when none of its files were wanted.
            let count = (handle.files.map(\.index).max() ?? file.index) + 1
            handle.setPriorities((0..<count).map { $0 == file.index ? .top : .normal })
        } else if downloadOthers {
            handle.setPriority(.top, forFile: file.index)
        } else {
            handle.selectOnly(fileIndex: file.index)
        }
        handle.resume()
        // Also makes a bad index fail now rather than inside the player.
        let warmUp = try StreamWarmUp(handle, fileIndex: file.index, startSeconds: startSeconds)
        let format = CustomMediaInput.formatHint(forExtension: url.pathExtension)
        let input = CustomMediaInput(formatHint: format, lateFonts: format == "matroska" ? Self.lateFonts(warmUp) : nil) {
            // Fetches ahead until the source is no longer played.
            _ = warmUp
            if let stream = try? handle.openStream(fileIndex: file.index) {
                return TorrentIOReader(stream: stream)
            }
            return EmptyIOReader()
        }
        Log.playback.notice("Streaming \(file.name, privacy: .public) from \(handle.infoHash, privacy: .public)")
        return PlaybackSource(url: url, method: .directPlay, sourceId: sourceId, input: input)
    }

    /// The fonts attached to the file, which the player doesn't wait for.
    private static func lateFonts(_ warmUp: StreamWarmUp) -> CustomMediaInput.LateFonts {
        let began = ContinuousClock.now
        func time() -> String { (ContinuousClock.now - began).formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1))) }
        return .init {
            let index = await warmUp.index()
            let isKnown = index?.knowsAttachments == true
            Log.playback.notice("\(isKnown ? "The file's structure was known" : "Could not tell the file's structure", privacy: .public) after \(time(), privacy: .public)")
            return isKnown
        } fonts: {
            guard let attachments = await warmUp.attachments() else {
                // Also when the player was closed before they came.
                Log.playback.notice("The file's fonts were not read")
                return []
            }
            let fonts = attachments.filter(\.isFont).map { FontAttachment(filename: $0.name, mimeType: $0.mimeType, data: $0.data) }
            if !fonts.isEmpty { Log.playback.notice("Got the file's \(fonts.count) fonts after \(time(), privacy: .public)") }
            return fonts
        }
    }
}

/// Reads nothing: what a source becomes when its torrent went away between two opens.
nonisolated final class EmptyIOReader: IOReader, @unchecked Sendable {
    func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 { -1 }
    func seek(offset: Int64, whence: Int32) -> Int64 { -1 }
    func close() {}
}
