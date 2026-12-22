//
//  TorrentSessionMemory.swift
//  BocchiPlayer
//
//  What makes a torrent session find peers quickly, kept from one launch to the next: the nodes of the
//  DHT it knew (from nothing, finding its way in takes several seconds) and the port it had, so that the
//  router's port mapping and the peers that know this Mac stay right.
//

import Foundation
import os
import KitaCore

nonisolated struct TorrentSessionMemory: Codable, Equatable, Sendable {
    /// The port the system picked, when Settings leave it to it.
    var port: UInt16?
    var dhtState: Data?

    /// Beside the torrents' resume data. None for tests, nor for a debug copy that leaves the torrents
    /// or the Library to the user's own: two copies can't have the same port.
    static var defaultFile: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard !AppConstants.isRunningTests, environment["BOCCHI_NO_TORRENTS"] == nil, environment["BOCCHI_LIBRARY"] == nil else { return nil }
        return TorrentLibrary.defaultFolder?.appendingPathComponent("session.plist")
    }

    /// Nothing when there is none yet or it can't be read: the session then starts from scratch.
    init(contentsOf file: URL?) {
        guard let file, let data = try? Data(contentsOf: file),
              let known = try? PropertyListDecoder().decode(Self.self, from: data) else { return }
        self = known
    }

    init(port: UInt16? = nil, dhtState: Data? = nil) {
        self.port = port
        self.dhtState = dhtState
    }

    func write(to file: URL) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try encoder.encode(self).write(to: file, options: .atomic)
        } catch {
            Log.playback.error("Could not keep the torrent session's state: \(error.localizedDescription, privacy: .public)")
        }
    }
}
