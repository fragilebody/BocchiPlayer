//
//  ListService.swift
//  BocchiPlayer
//
//  The service that keeps the user's list: AniList or MyAnimeList, whichever they signed in to. Only
//  `AnimeCatalog` talks to it, so keeping answers, undo and what is refused are the same for both.
//  Everything else about an anime comes from AniList either way, and so do the ids.
//

import Foundation
import KitaCore

nonisolated protocol ListService: AnyObject, Sendable {
    var kind: ServerKind { get }

    func viewer() async throws -> ALViewer

    /// The user's lists, the entries changed last first.
    func lists(of viewerId: Int) async throws -> [ALListGroup]

    /// What AniList answered at `asked` with the user's entries on it, and when those are from.
    /// AniList's answers come with them.
    func listed(_ media: [ALMedia], asked: Date) -> (media: [ALMedia], asOf: Date)

    /// The user's entry for `media`, which AniList has just answered with, as it is now.
    func entry(of media: ALMedia) async throws -> ALListEntry?

    /// Changes the entry (`media` has it as it is), or puts the anime on the list.
    /// - Returns: The entry as the service has it afterwards.
    func save(_ change: AniListClient.EntryChange, to media: ALMedia) async throws -> ALListEntry

    func remove(_ entry: ALListEntry, of media: ALMedia) async throws

    /// Forgets the answers it keeps itself (Clear Cache, signing out).
    func forgetKept()
}

/// A service that has favourites besides the lists.
nonisolated protocol FavouritesService: ListService {
    func toggleFavourite(mediaId: Int) async throws
}

nonisolated extension AniListClient: FavouritesService {
    var kind: ServerKind { .anilist }

    func lists(of viewerId: Int) async throws -> [ALListGroup] { try await userLists(userId: viewerId) }

    func listed(_ media: [ALMedia], asked: Date) -> (media: [ALMedia], asOf: Date) { (media, asked) }

    func entry(of media: ALMedia) async throws -> ALListEntry? { media.mediaListEntry }

    func save(_ change: EntryChange, to media: ALMedia) async throws -> ALListEntry {
        try await saveEntry(mediaId: media.id, change)
    }

    func remove(_ entry: ALListEntry, of media: ALMedia) async throws { try await deleteEntry(entryId: entry.id) }

    func forgetKept() {}
}
