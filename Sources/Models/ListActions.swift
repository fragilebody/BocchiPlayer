//
//  ListActions.swift
//  BocchiPlayer
//
//  Changes to the user's lists from cards and pages.
//

import Foundation
import KitaCore
#if os(macOS)
import AppKit
#endif

/// List changes from cards and pages, with errors shown the app's usual way.
@MainActor
enum ListActions {
    static func setStatus(_ status: ALListStatus, for media: ALMedia) {
        guard status != media.mediaListEntry?.status else { return }
        let service = AnimeCatalog.shared.service.kind
        edit(media, undo: "Status Change", failure: "Couldn't update your list") {
            ListProgress.afterPicking(status, for: $0, on: service)
        }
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

    /// What is asked before `remove`: the service deletes the rating and notes with the entry, and Undo can't
    /// bring notes back.
    static func removalQuestion(_ media: ALMedia) -> (title: String, message: String) {
        ("Remove \(media.title.display(BocchiSettings.shared.titleLanguage)) from your list?",
         "\(AnimeCatalog.shared.service.kind.displayName) deletes its status, progress, rating and notes. This can't be undone.")
    }

    #if os(macOS)
    static func confirmRemoval(_ media: ALMedia) {
        let question = removalQuestion(media)
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { remove(media) }
    }
    #endif

    /// Only after asking (`removalQuestion`).
    static func remove(_ media: ALMedia) {
        Task {
            do {
                try await AnimeCatalog.shared.edit(media.id, by: .user) { _ in .remove }
            } catch {
                AppState.shared.errorMessage = "Couldn't update your list: \(error.localizedDescription)"
            }
        }
    }
}
