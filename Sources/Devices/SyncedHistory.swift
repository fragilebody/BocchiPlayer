//
//  SyncedHistory.swift
//  BocchiPlayer
//
//  Where each episode was left off and the History page, on all of the user's devices. It goes from history to
//  history and never through `AnimeServer`: the device that played an episode has told AniList already.
//

import Foundation

nonisolated extension WatchHistory.Entry {
    /// When it was left as it is.
    var changed: Date { changedAt ?? updatedAt }

    /// What two devices have of an episode, as one: the later position, and the later viewing. The same
    /// whichever comes first.
    func merged(with other: Self) -> Self {
        func isLater(_ a: Self, _ b: Self) -> Bool {
            (a.changed, a.isPlayed ? 1 : 0, a.positionSeconds, a.durationSeconds, a.updatedAt)
                > (b.changed, b.isPlayed ? 1 : 0, b.positionSeconds, b.durationSeconds, b.updatedAt)
        }
        var out = isLater(other, self) ? other : self
        // Taken off the History page is for good, unless it was played since.
        let mine = viewing ?? .init(), theirs = other.viewing ?? .init()
        if mine.at == theirs.at {
            out.viewing = .init(at: mine.at, isHidden: mine.isHidden || theirs.isHidden)
        } else {
            out.viewing = (mine.at ?? .distantPast) > (theirs.at ?? .distantPast) ? mine : theirs
        }
        return out
    }
}

@MainActor
final class SyncedHistory: SyncedData {
    private static let prefix = "history/"

    /// What is sent of an entry. New fields must be optional: the user's devices are updated at different times.
    nonisolated private struct Content: Codable {
        var position: Double
        var duration: Double
        var played: Bool
        var updated: Date
        var changed: Date
        var viewed: Date?
        var hidden: Bool

        init(_ entry: WatchHistory.Entry) {
            position = entry.positionSeconds
            duration = entry.durationSeconds
            played = entry.isPlayed
            updated = entry.updatedAt
            changed = entry.changed
            viewed = entry.viewing?.at
            hidden = entry.viewing?.isHidden ?? false
        }

        var entry: WatchHistory.Entry {
            .init(positionSeconds: position, durationSeconds: duration, isPlayed: played, updatedAt: updated,
                  viewing: .init(at: viewed, isHidden: hidden), changedAt: changed == updated ? nil : changed)
        }
    }

    private let history: WatchHistory
    private let changed: () -> Void

    /// - Parameter changed: Called when another device's changes came in.
    init(history: WatchHistory, changed: @escaping () -> Void) {
        self.history = history
        self.changed = changed
    }

    var prefixes: [String] { [Self.prefix] }

    func contents() -> [String: Data] {
        // A file played by itself (`LocalFileID`) is only here, and its name may be private.
        Dictionary(uniqueKeysWithValues: history.all.filter { AnimeID($0.key) != nil }.map { (Self.prefix + $0.key, SyncCoding.encode(Content($0.value))) })
    }

    func merge(_ incoming: [String: Data], isFirst: Bool) -> [String: Data] {
        let entries = incoming.compactMapValues { SyncCoding.decode($0, as: Content.self) }
        if history.merge(Dictionary(uniqueKeysWithValues: entries.map { (String($0.key.dropFirst(Self.prefix.count)), $0.value.entry) })) { changed() }
        return entries.mapValues(SyncCoding.encode)
    }
}
