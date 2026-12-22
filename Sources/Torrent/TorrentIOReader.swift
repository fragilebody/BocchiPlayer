//
//  TorrentIOReader.swift
//  BocchiPlayer
//
//  Feeds AetherEngine straight from a torrent: the engine's demuxer reads through this, and each
//  read waits for (and pulls forward) the pieces it needs. No local HTTP server is involved.
//

import Foundation
import AetherEngine
import TorrentKit

final class TorrentIOReader: IOReader, @unchecked Sendable {
    private let stream: TorrentStream
    private let lock = NSLock()
    private var position: Int64 = 0

    /// FFmpeg's `AVSEEK_SIZE` and `AVSEEK_FORCE`.
    private static let seekSize: Int32 = 0x10000
    private static let seekForce: Int32 = 0x20000

    init(stream: TorrentStream) {
        self.stream = stream
    }

    func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 {
        guard let buffer, size > 0 else { return 0 }
        let at = lock.withLock { position }
        let count = stream.read(into: buffer, offset: at, length: Int(size))
        guard count >= 0 else { return -1 }
        lock.withLock { position = at + Int64(count) }
        return Int32(count)
    }

    func seek(offset: Int64, whence: Int32) -> Int64 {
        let mode = whence & ~Self.seekForce
        if mode == Self.seekSize { return stream.size }
        return lock.withLock {
            let base: Int64
            switch mode {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = position
            case SEEK_END: base = stream.size
            default: return -1
            }
            let target = base + offset
            guard target >= 0 else { return -1 }
            position = target
            return target
        }
    }

    /// The engine is done with this reader: its pieces no longer need deadlines.
    func close() {
        stream.cancel()
    }

    /// Unblocks a waiting read; the engine may go on reading afterwards.
    func cancel() {
        stream.interrupt()
    }

    /// A second cursor (seek-bar thumbnails, side demuxers) over the same file.
    func makeIndependentReader() -> IOReader? {
        guard let other = try? stream.torrent.openStream(fileIndex: stream.fileIndex) else { return nil }
        other.readaheadBytes = 4 * 1024 * 1024
        // The torrent goes on fetching what plays.
        other.isBackground = true
        return TorrentIOReader(stream: other)
    }

    /// A torrent's video file is never a disc image worth probing for.
    var discImageProbeEnabled: Bool { false }
}
