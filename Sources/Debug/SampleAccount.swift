//
//  SampleAccount.swift
//  BocchiPlayer
//
//  Development only: `BOCCHI_SAMPLE_ACCOUNT=<file>` signs in to a made-up account for one launch, for
//  pictures of the app that show nobody's lists. AniList is asked as a guest; the lists come from the
//  file, and nothing can change them. The user's own sign-in isn't read or replaced.
//

#if DEBUG
import Foundation
import KitaCore

nonisolated struct SampleAccount: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        var id: Int
        var status: ALListStatus
        var progress: Int
        var score: Double
    }

    var name: String
    /// The address of its picture.
    var avatar: String
    /// In the order the lists show them.
    var entries: [Entry]

    static let current: SampleAccount? = ProcessInfo.processInfo.environment["BOCCHI_SAMPLE_ACCOUNT"].map { path in
        do {
            return try JSONDecoder().decode(SampleAccount.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            // Never on with the user's own account instead: their lists would end up in the pictures.
            fatalError("BOCCHI_SAMPLE_ACCOUNT can't be read: \(error)")
        }
    }

    /// No account of AniList's has it.
    private static let id = -1

    var session: ServerSession {
        ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site, userId: String(Self.id), userName: name)
    }

    var viewer: ALViewer { ALViewer(id: Self.id, name: name, avatar: .init(large: avatar, medium: avatar)) }

    /// `media` with this account's list state.
    func listed(_ media: ALMedia) -> ALMedia {
        var media = media
        media.mediaListEntry = entries.first { $0.id == media.id }.map {
            ALListEntry(id: $0.id, status: $0.status, progress: $0.progress, score: $0.score)
        }
        return media
    }

    func lists(from client: AniListClient) async throws -> [ALListGroup] {
        var found: [Int: ALMedia] = [:]
        for start in stride(from: 0, to: entries.count, by: 50) {
            let ids = entries[start..<min(start + 50, entries.count)].map(\.id)
            for media in try await client.page(ALSearch(ids: ids)).media { found[media.id] = media }
        }
        return ALListStatus.allCases.map { status in
            ALListGroup(status: status, entries: entries.filter { $0.status == status }.compactMap { found[$0.id].map { .init(media: $0) } })
        }
    }
}
#endif
