//
//  ListEdits.swift
//  BocchiPlayer
//
//  The user's own changes to their AniList entries: what to ask about first, and Undo.
//

import AppKit
import KitaCore

/// Everything undoing puts back: the list entry, and where its episodes were left off on this Mac.
nonisolated struct ListSnapshot: Equatable, Sendable {
    /// Whose list it is.
    var account: Int?
    var entry: ALListEntry?
    var history: [String: WatchHistory.Entry]

    /// The same entry as far as the user can tell; AniList changes its id and date by itself.
    static func same(_ a: ALListEntry?, _ b: ALListEntry?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.status == b.status && (a.progress ?? 0) == (b.progress ?? 0) && (a.repeat ?? 0) == (b.repeat ?? 0)
            && (a.score ?? 0) == (b.score ?? 0) && same(a.startedAt, b.startedAt) && same(a.completedAt, b.completedAt)
    }

    /// AniList answers "no date" as one without a year, month or day.
    private static func same(_ a: ALFuzzyDate?, _ b: ALFuzzyDate?) -> Bool {
        (a ?? ALFuzzyDate()) == (b ?? ALFuzzyDate())
    }
}

/// Offers Edit ▸ Undo (and Redo) for changes to the list.
@MainActor
final class ListEdits {
    static let shared = ListEdits(catalog: .shared, history: .shared)

    private let catalog: AnimeCatalog
    private let history: WatchHistory
    /// The main window's, unless a test brings its own.
    private let undoManager: () -> UndoManager?

    init(catalog: AnimeCatalog, history: WatchHistory,
         undoManager: @escaping () -> UndoManager? = { NSApp.mainWindow?.undoManager }) {
        self.catalog = catalog
        self.history = history
        self.undoManager = undoManager
    }

    func snapshot(_ mediaId: Int) -> ListSnapshot {
        ListSnapshot(account: catalog.viewer?.id, entry: catalog.cached(mediaId)?.mediaListEntry, history: history.entries(of: mediaId))
    }

    /// Makes `change` and offers to undo it. An error means AniList didn't take it.
    func perform(_ name: String, mediaId: Int, _ change: () async throws -> Void) async throws {
        let before = snapshot(mediaId)
        try await change()
        offerUndo(name, mediaId: mediaId, since: before)
    }

    /// Offers to go back to `before`, if AniList's entry has changed since. One that hasn't was not
    /// told yet (it waits to be sent), and there is nothing to undo.
    func offerUndo(_ name: String, mediaId: Int, since before: ListSnapshot) {
        let after = snapshot(mediaId)
        guard !ListSnapshot.same(before.entry, after.entry) else { return }
        register(name, mediaId: mediaId, from: after, to: before)
    }

    private func register(_ name: String, mediaId: Int, from: ListSnapshot, to: ListSnapshot) {
        guard let manager = undoManager() else { return }
        manager.registerUndo(withTarget: self) { edits in
            // Undo is called on the main thread. Registering now, not after AniList answers, is
            // what makes this the redo.
            MainActor.assumeIsolated {
                edits.register(name, mediaId: mediaId, from: to, to: from)
                edits.lastRestore = Task { await edits.restore(mediaId, from: from, to: to) }
            }
        }
        manager.setActionName(name)
    }

    /// The restore Undo last started, so tests can await it.
    private(set) var lastRestore: Task<Void, Never>?

    /// Puts `to` back, unless the entry has been changed again since (watching on, or on the site).
    private func restore(_ mediaId: Int, from: ListSnapshot, to: ListSnapshot) async {
        guard from.account == catalog.viewer?.id else {
            AppState.shared.errorMessage = "Couldn't undo: the change was made with another AniList account."
            return
        }
        do {
            let current = try await catalog.media(mediaId, policy: .refresh)
            guard ListSnapshot.same(current.mediaListEntry, from.entry) else {
                AppState.shared.errorMessage = "Couldn't undo: this anime's list entry has changed since."
                return
            }
            // Before the entry: saving it makes the pages read both again.
            history.replace(from.history, with: to.history)
            do {
                if let entry = to.entry {
                    try await catalog.save(.restoring(entry), mediaId: mediaId, by: .user)
                } else {
                    try await catalog.removeFromList(mediaId: mediaId)
                }
            } catch {
                history.replace(to.history, with: from.history)
                throw error
            }
            AppState.shared.noteWatchStateRecorded()
        } catch {
            AppState.shared.errorMessage = "Couldn't undo: \(error.localizedDescription)"
        }
    }

    // MARK: - An anime's page

    /// The questions and Undo for the page's watched button.
    var markingHooks: MarkingHooks {
        MarkingHooks { [catalog] item, played in
            guard !played, catalog.isSignedIn, let id = AnimeID(item.id), let media = catalog.cached(id.mediaId) else { return nil }
            return ListProgress.unwatchWarning(episode: id.episode, of: media,
                                               title: media.title.display(BocchiSettings.shared.titleLanguage))
        } willMark: { [weak self] item, played in
            guard let self, let id = AnimeID(item.id) else { return nil }
            let before = snapshot(id.mediaId)
            return { self.offerUndo(played ? "Mark as Watched" : "Mark as Unwatched", mediaId: id.mediaId, since: before) }
        }
    }
}
