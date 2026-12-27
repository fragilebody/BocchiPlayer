//
//  ListEdits.swift
//  BocchiPlayer
//
//  The user's own changes to their list: what to ask about first, and Undo.
//

import Foundation
import KitaCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Offers Edit ▸ Undo (and Redo) for changes to the list, and checks that what the user was asked
/// still holds when the change is made.
@MainActor
final class ListEdits {
    static let shared = ListEdits(catalog: .shared, history: .shared)

    /// Something the user marked on a page, until the server was told.
    struct Mark: Sendable {
        var name: String
        /// What the user was asked about, if anything.
        var warning: String?
        var history: [String: WatchHistory.Entry]
    }

    /// A change that can be undone: what it did to the entry, and to the episodes on this Mac.
    private struct Step {
        var name: String
        var mediaId: Int
        var account: String?
        var from: ALListEntry?
        var to: ALListEntry?
        var historyFrom: [String: WatchHistory.Entry]
        var historyTo: [String: WatchHistory.Entry]

        var reversed: Step {
            Step(name: name, mediaId: mediaId, account: account, from: to, to: from,
                 historyFrom: historyTo, historyTo: historyFrom)
        }
    }

    private let catalog: AnimeCatalog
    private let history: WatchHistory
    /// The main window's, unless a test brings its own.
    private let undoManager: () -> UndoManager?
    private var marks: [String: Mark] = [:]
    /// The last question asked about an item, answered or not.
    private var asked: (itemId: String, warning: String?)?
    /// The restore Undo last started. The next one waits for it; tests await it.
    private(set) var lastRestore: Task<Void, Never>?

    init(catalog: AnimeCatalog, history: WatchHistory, undoManager: (() -> UndoManager?)? = nil) {
        self.catalog = catalog
        self.history = history
        self.undoManager = undoManager ?? { Self.windowUndoManager }
    }

    private static var windowUndoManager: UndoManager? {
        #if os(macOS)
        NSApp.mainWindow?.undoManager
        #else
        UIApplication.shared.appWindow?.undoManager
        #endif
    }

    /// Makes the change `change` works out from what AniList has now (nil: none needed), and offers
    /// to undo it.
    func perform(_ name: String, mediaId: Int,
                 _ change: @escaping @Sendable (ALMedia) -> AniListClient.EntryChange?) async throws {
        let edit = try await catalog.edit(mediaId, by: .user) { media in change(media).map { .change($0) } ?? .nothing }
        if let edit { offerUndo(name, mediaId: mediaId, edit, historyBefore: history.entries(of: mediaId)) }
    }

    private func offerUndo(_ name: String, mediaId: Int, _ edit: AnimeCatalog.ListEdit,
                           historyBefore: [String: WatchHistory.Entry]) {
        register(Step(name: name, mediaId: mediaId, account: catalog.viewer?.account, from: edit.after, to: edit.before,
                      historyFrom: history.entries(of: mediaId), historyTo: historyBefore))
    }

    private func register(_ step: Step) {
        guard let manager = undoManager() else { return }
        manager.registerUndo(withTarget: self) { edits in
            // Undo is called on the main thread. Registering now, not after AniList answers, is
            // what makes this the redo.
            MainActor.assumeIsolated {
                edits.register(step.reversed)
                let previous = edits.lastRestore
                edits.lastRestore = Task {
                    await previous?.value
                    await edits.restore(step)
                }
            }
        }
        manager.setActionName(step.name)
    }

    /// Puts back what the change replaced and nothing else, unless that was changed again since.
    private func restore(_ step: Step) async {
        guard step.account == catalog.viewer?.account else {
            AppState.shared.errorMessage = "Couldn't undo: \(ListChangeRefused.accountChanged.localizedDescription)"
            return
        }
        do {
            // Before the entry: saving it makes the pages read both again.
            history.replace(step.historyFrom, with: step.historyTo)
            let from = step.from, to = step.to
            try await catalog.edit(step.mediaId, by: .user) { media in
                try Self.action(from: from, to: to, now: media.mediaListEntry)
            }
            AppState.shared.noteWatchStateRecorded()
        } catch {
            history.replace(step.historyTo, with: step.historyFrom)
            AppState.shared.errorMessage = "Couldn't undo: \(error.localizedDescription)"
            // It may work later (AniList couldn't be reached): the step stays.
            if !(error is ListChangeRefused) { register(step) }
        }
    }

    /// What turns `from` back into `to`, when the entry is now `now`.
    nonisolated static func action(from: ALListEntry?, to: ALListEntry?, now: ALListEntry?) throws -> AnimeCatalog.ListAction {
        guard let from else {
            // It was taken off the list by undoing: put it back, unless it is there again.
            guard now == nil, let to else { throw ListChangeRefused.changedElsewhere }
            return .change(.turning(nil, into: to))
        }
        guard let now else { throw ListChangeRefused.changedElsewhere }
        guard let to else {
            // The change put it on the list. Gone again only if nothing was added to it since.
            guard AniListClient.EntryChange.turning(from, into: now).isEmpty else { throw ListChangeRefused.changedElsewhere }
            return .remove
        }
        // Only the values the change touched have to be as it left them.
        guard AniListClient.EntryChange.turning(to, into: from).isIn(now) else { throw ListChangeRefused.changedElsewhere }
        let change = AniListClient.EntryChange.turning(from, into: to)
        return change.isEmpty ? .nothing : .change(change)
    }

    // MARK: - An anime's page

    /// The questions and Undo for the page's watched button.
    var markingHooks: MarkingHooks {
        MarkingHooks { [weak self] item, played in
            guard let self else { return nil }
            let warning = played ? nil : warning(for: item.id)
            asked = (item.id, warning)
            return warning
        } willMark: { [weak self] item, played in
            guard let self, let id = AnimeID(item.id) else { return nil }
            marks[item.id] = Mark(name: played ? "Mark as Watched" : "Mark as Unwatched",
                                  warning: asked?.itemId == item.id ? asked?.warning : nil,
                                  history: history.entries(of: id.mediaId))
            return { self.marks[item.id] = nil }
        }
    }

    private func warning(for itemId: String) -> String? {
        guard catalog.isSignedIn, let id = AnimeID(itemId), let media = catalog.cached(id.mediaId) else { return nil }
        return ListProgress.unwatchWarning(episode: id.episode, of: media, title: Self.title(media), on: catalog.service.kind)
    }

    private static func title(_ media: ALMedia) -> String { media.title.display(BocchiSettings.shared.titleLanguage) }

    /// The mark being made on a page, if the user made it there.
    func mark(_ itemId: String) -> Mark? { marks[itemId] }

    /// The mark reached the user's list.
    func marked(_ itemId: String, _ mark: Mark, _ edit: AnimeCatalog.ListEdit) {
        guard let id = AnimeID(itemId) else { return }
        offerUndo(mark.name, mediaId: id.mediaId, edit, historyBefore: mark.history)
    }

    /// The mark wasn't made: the list has something else than the page showed, or can't have the anime.
    func refused(_ itemId: String, _ refusal: ListChangeRefused) {
        AppState.shared.errorMessage = refusal == .notOnMyAnimeList
            ? "MyAnimeList doesn't have this anime, so it is only marked on this device."
            : "Nothing was changed: this anime's list entry has changed on \(catalog.service.kind.displayName) since the page loaded. Check it and try again."
        AppState.shared.noteWatchStateRecorded()
    }
}
