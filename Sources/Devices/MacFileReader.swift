//
//  MacFileReader.swift
//  BocchiPlayer
//
//  One place in a file on the user's Mac, for the player.
//

import AetherEngine
import Foundation
import os

final class MacFileReader: IOReader, @unchecked Sendable {
    private let file: MacFile
    private let patience: TimeInterval?
    private let id = UUID()
    private let state = OSAllocatedUnfairLock(initialState: (position: Int64(0), interrupts: 0, isClosed: false))

    /// FFmpeg's `AVSEEK_SIZE` and `AVSEEK_FORCE`.
    private static let seekSize: Int32 = 0x10000, seekForce: Int32 = 0x20000

    convenience init(_ file: MacFile) { self.init(file, ahead: 48 << 20, isMain: true, patience: nil) }

    private init(_ file: MacFile, ahead: Int64, isMain: Bool, patience: TimeInterval?) {
        self.file = file
        self.patience = patience
        file.open(id, ahead: ahead, isMain: isMain)
    }

    deinit { file.close(id) }

    func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 {
        guard let buffer, size > 0 else { return 0 }
        let (position, interrupts, isClosed) = state.withLock { $0 }
        guard !isClosed else { return -1 }
        let count = file.read(id, at: position, into: buffer, size: Int(size), patience: patience) {
            state.withLock { $0.interrupts != interrupts || $0.isClosed }
        }
        if count > 0 { state.withLock { $0.position = position + Int64(count) } }
        return Int32(count)
    }

    func seek(offset: Int64, whence: Int32) -> Int64 {
        let mode = whence & ~Self.seekForce, size = file.file.size
        if mode == Self.seekSize { return size }
        return state.withLock {
            let base: Int64
            switch mode {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = $0.position
            case SEEK_END: base = size
            default: return -1
            }
            guard base + offset >= 0 else { return -1 }
            $0.position = base + offset
            return $0.position
        }
    }

    func close() {
        state.withLock { $0.isClosed = true }
        file.close(id)
    }

    /// Unblocks a waiting read; the engine may go on reading afterwards.
    func cancel() {
        state.withLock { $0.interrupts += 1 }
        file.wake()
    }

    /// For subtitles and the seek bar's previews. The player asks again when one fails.
    func makeIndependentReader() -> IOReader? { MacFileReader(file, ahead: 2 << 20, isMain: false, patience: 15) }

    var discImageProbeEnabled: Bool { false }
}
