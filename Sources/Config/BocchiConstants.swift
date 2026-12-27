//
//  BocchiConstants.swift
//  BocchiPlayer
//
//  BocchiPlayer's own constants. The player's tuning values are KitaCore's `AppConstants`.
//

import Foundation

enum BocchiConstants {
    enum AniList {
        /// BocchiPlayer's AniList API client (anilist.co/settings/developer), redirecting to `redirectURL`.
        static let clientID = "57644"
        static let callbackScheme = "bocchiplayer"
        static let redirectURL = URL(string: "bocchiplayer://auth")!
        static let graphQL = URL(string: "https://graphql.anilist.co")!
        static var authorizeURL: URL {
            URL(string: "https://anilist.co/api/v2/oauth/authorize?client_id=\(clientID)&response_type=token")!
        }
        /// What a session's `serverURL` is: AniList itself.
        static let site = URL(string: "https://anilist.co")!
    }

    nonisolated enum MyAnimeList {
        /// BocchiPlayer's MyAnimeList API client. Without one, signing in to MyAnimeList isn't offered.
        ///
        /// Register it at https://myanimelist.net/apiconfig (Create ID): app type "other", which has no client
        /// secret, and `redirectURL` as the App Redirect URL. Its "Client ID" goes here; it isn't a secret.
        private static let registeredClientID = "2994f101bd2d1c7987513606c32d0a08"
        static let redirectURL = URL(string: "bocchiplayer://mal-auth")!
        static let site = URL(string: "https://myanimelist.net")!
        static var authorize: URL { (testServer ?? site).appending(path: "v1/oauth2/authorize") }
        static var token: URL { (testServer ?? site).appending(path: "v1/oauth2/token") }
        static var api: URL { (testServer ?? URL(string: "https://api.myanimelist.net")!).appending(path: "v2") }

        static var clientID: String {
            #if DEBUG
            // `BOCCHI_MAL_CLIENT_ID=<id>`: one to try before it is in the code.
            if let id = ProcessInfo.processInfo.environment["BOCCHI_MAL_CLIENT_ID"], !id.isEmpty { return id }
            #endif
            return registeredClientID
        }
        static var isOffered: Bool { !clientID.isEmpty }

        /// `BOCCHI_MAL_SERVER=http://localhost:8080`: a stand-in for MyAnimeList, sign-in page and all.
        private static var testServer: URL? {
            #if DEBUG
            ProcessInfo.processInfo.environment["BOCCHI_MAL_SERVER"].flatMap(URL.init(string:))
            #else
            nil
            #endif
        }
    }

    /// How long AniList's answers are used before asking again. AniList allows about 30 requests a
    /// minute; pages go over that quickly when each visit asks again. Long on purpose: an entry is
    /// asked again anyway once its next episode has aired (`AnimeCatalog.isFresh`), the user's own
    /// changes update the kept lists at once, and View ▸ Refresh always asks.
    nonisolated enum Cache {
        static let lists: TimeInterval = 15 * 60
        static let browse: TimeInterval = 3 * 3600
        static let textSearch: TimeInterval = 3600
        static let media: TimeInterval = 12 * 3600
        static let schedule: TimeInterval = 6 * 3600
        static let pastSchedule: TimeInterval = 3 * 24 * 3600
        static let aniZip: TimeInterval = 24 * 3600
        /// An ani.zip answer without AniDB's id, or that it has nothing (`AniZipClient.maxAge`).
        static let aniZipUnlinked: TimeInterval = 3600
        /// How long pages and the home rows wait for ani.zip's episode pictures and titles not kept yet.
        static let homeEpisodeDataWait: Duration = .seconds(3)
        /// How long finding a torrent waits for ani.zip's ids, which some sources search by.
        static let playbackDataWait: Duration = .seconds(10)
        /// How long a page fetched ahead (`PagePreloader`), or refreshed, waits for ani.zip and TMDB before it goes on to the pictures.
        static let preloadWait: Duration = .seconds(10)
        /// How soon ani.zip or TMDB are asked again for an episode their kept answer has nothing
        /// for (it came out since): often enough to pick it up, without asking on every visit for
        /// a show the sources haven't caught up on.
        static let missingEpisodeRetry: TimeInterval = 15 * 60
        /// TMDB's series, films and finished seasons.
        static let tmdb: TimeInterval = 7 * 24 * 3600
        /// A TMDB season still airing, or whose last episode aired within `tmdbSettledSeason`: new
        /// episodes, titles and stills are still coming.
        static let tmdbAiringSeason: TimeInterval = 12 * 3600
        static let tmdbSettledSeason: TimeInterval = 14 * 24 * 3600
        /// Where a show's picture is (`BackdropClient`): it changes with a new season.
        static let backdrop: TimeInterval = 7 * 24 * 3600
        /// That there is none.
        static let backdropMissing: TimeInterval = 24 * 3600
        /// One that stood in for a service that didn't answer.
        static let backdropStandIn: TimeInterval = 3600
        /// What AniList says of an anime on a MyAnimeList list that is over. One still airing: `media`.
        static let finishedCard: TimeInterval = 14 * 24 * 3600
        /// That AniList doesn't have it.
        static let cardMissing: TimeInterval = 7 * 24 * 3600
        static let kitsu: TimeInterval = 14 * 24 * 3600
        /// That Kitsu has no banner.
        static let kitsuMissing: TimeInterval = 24 * 3600
        /// How long Kitsu, or our server, isn't asked after it couldn't be reached.
        static let picturePause: TimeInterval = 5 * 60
    }

    nonisolated enum Artwork {
        /// Pixels wide. TMDB's picture of the whole show is better than a season's banner smaller than this.
        static let smallestBanner = 1000
    }

    nonisolated enum TMDB {
        /// How long a page or row waits for TMDB data not kept yet before showing AniList's.
        static let wait: Duration = .seconds(3)
        /// Cast members shown on a page.
        static let castLimit = 20
    }

    enum Playback {
        /// The longest a resume point waits in memory during playback before it's written to disk.
        /// Stopping and quitting write it at once.
        static let historySaveInterval: TimeInterval = 30
    }

    enum Library {
        /// How long before a video whose anime wasn't found is looked up again.
        static let retryInterval: TimeInterval = 24 * 60 * 60
        /// How long before trying again when AniList or ani.zip couldn't be reached.
        static let unreachableRetry: Duration = .seconds(5 * 60)
    }

    enum Torrent {
        /// Video files a torrent may hold, by extension.
        static let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "avi", "webm", "mov", "ts", "m2ts", "wmv", "flv"]
        /// Where torrents are saved unless Settings say otherwise.
        static var defaultDownloadFolder: URL {
            #if os(iOS)
            // iOS empties Caches when space runs low, also of what is to be kept.
            return folder(in: .applicationSupportDirectory, "Downloads")
            #else
            return folder(in: .cachesDirectory, "Torrents")
            #endif
        }

        static func folder(in directory: FileManager.SearchPathDirectory, _ name: String) -> URL {
            let base = FileManager.default.urls(for: directory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
                .appendingPathComponent(name, isDirectory: true)
        }
        /// How long a torrent may take to send its file list before playback gives up.
        static let metadataTimeout: Duration = .seconds(90)
    }

    enum Updates {
        static let latestReleaseURL = URL(string: "https://api.github.com/repos/fragilebody/BocchiPlayer/releases/latest")!
        static let releasesPageURL = URL(string: "https://github.com/fragilebody/BocchiPlayer/releases")!
        static let checkInterval: TimeInterval = 24 * 3600
        static let launchCheckDelay: Duration = .seconds(5)
        static var downloadCacheFolder: URL {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
                .appendingPathComponent("Updates", isDirectory: true)
        }
    }

    /// The id of a guest session (signed in to nothing; lists and progress stay on this Mac).
    static let guestUserID = "guest"
    static let guestToken = "guest"
}
