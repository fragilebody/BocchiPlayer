//
//  ListActions.swift
//  BocchiPlayer
//
//  Changes to the user's AniList lists from cards and pages.
//

import AppKit
import KitaCore

/// List changes from cards and pages, with errors shown the app's usual way.
@MainActor
enum ListActions {
    static func setStatus(_ status: ALListStatus, for media: ALMedia) {
        guard status != media.mediaListEntry?.status else { return }
        edit(media, undo: "Status Change", failure: "Couldn't update your list") { ListProgress.afterPicking(status, for: $0) }
    }

    static func setScore(_ score: Double, format: ALScoreFormat, for media: ALMedia) {
        let normalized = format.normalized(score)
        if normalized <= 0, media.mediaListEntry == nil { return }
        edit(media, undo: "Rating Change", failure: "Couldn't update your rating") { _ in
            AniListClient.EntryChange(score: normalized)
        }
    }

    private static func edit(_ media: ALMedia, undo name: String, failure: String,
                             _ change: @escaping @Sendable (ALMedia) -> AniListClient.EntryChange?) {
        Task {
            do {
                try await ListEdits.shared.perform(name, mediaId: media.id, change)
            } catch {
                AppState.shared.errorMessage = "\(failure): \(error.localizedDescription)"
            }
        }
    }

    /// Asks first: AniList deletes the rating and notes with the entry, and Undo can't bring notes back.
    static func confirmRemoval(_ media: ALMedia) {
        let alert = NSAlert()
        alert.messageText = "Remove \(media.title.display(BocchiSettings.shared.titleLanguage)) from your list?"
        alert.informativeText = "AniList deletes its status, progress, rating and notes. This can't be undone."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { remove(media) }
    }

    private static func remove(_ media: ALMedia) {
        Task {
            do {
                try await AnimeCatalog.shared.edit(media.id, by: .user) { _ in .remove }
            } catch {
                AppState.shared.errorMessage = "Couldn't update your list: \(error.localizedDescription)"
            }
        }
    }
}
