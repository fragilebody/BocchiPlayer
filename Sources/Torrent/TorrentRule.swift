//
//  TorrentRule.swift
//  BocchiPlayer
//
//  When torrents may use the network on iOS: which of them, and whether any at all. The Mac has no such rule.
//  `TorrentRunner` (iOS) keeps it up to date, `TorrentManager.follow` carries it out.
//

import Foundation

nonisolated struct TorrentRule: Equatable, Sendable {
    /// `unknown` until iOS has said: it might be mobile data.
    enum Network: Sendable { case unlimited, mobile, unknown }

    /// What a torrent is wanted for now.
    enum Use: CaseIterable, Sendable {
        /// The episode playing or about to.
        case streaming
        /// Its file list has to come first.
        case fileList
        /// Kept on disk, and not all there.
        case keeping
        /// Not finished, and nobody waits for it.
        case rest
        /// It has everything.
        case sharing
    }

    var isAppOpen = true
    var network = Network.unlimited
    /// The user said yes, for now or always.
    var allowsMobileData = false
    /// iOS lets kept downloads go on with the app left (`DownloadTask`).
    var hasTask = false

    func allows(_ use: Use) -> Bool {
        switch network {
        case .unknown:
            return false
        case .mobile:
            // Only what the user waits for. The rest, also what is kept, waits for Wi-Fi.
            guard allowsMobileData else { return false }
            return use == .streaming || use == .fileList && (isAppOpen || hasTask)
        case .unlimited:
            return isAppOpen || use == .streaming || hasTask && (use == .keeping || use == .fileList)
        }
    }

    /// Whether the session runs at all, with torrents wanted for `uses`. With the app open it may: a torrent added
    /// then goes at once.
    func runs(for uses: some Sequence<Use>) -> Bool {
        if isAppOpen { return network == .unlimited || network == .mobile && allowsMobileData }
        return uses.contains(where: allows)
    }
}
