//
//  AppLaunch.swift
//  BocchiPlayer
//
//  What the Mac app and the iOS app both do as they start: the services, the sign-in, and the switches
//  for development.
//

import Foundation
import os
import KitaCore
import TorrentKit

@MainActor
enum AppLaunch {
    /// Everything that runs without a window, once, before the first one.
    static func setUp() {
        // The provider this app signs in to; servers are only made at sign-in, after this.
        ServerRegistry.register(.anilist) { AnimeServer() }
        // First, so the engine's lines from launch on reach its log file.
        BocchiDiagnostics.install()
        PlaybackOrigin.install()
        #if DEBUG
        // `KITA_CACHE=<folder>` (`AppConstants.Offline`) also for the system's cache, which Clear Cache empties.
        if ProcessInfo.processInfo.environment["KITA_CACHE"]?.isEmpty == false {
            URLCache.shared = URLCache(memoryCapacity: 4 << 20, diskCapacity: 64 << 20,
                                       directory: AppConstants.Offline.cacheFolder.appendingPathComponent("HTTP", isDirectory: true))
        }
        #endif

        if !AppConstants.isRunningTests {
            Task.detached(priority: .utility) {
                ImageStore.shared.trim()
                let cutoff = Date().addingTimeInterval(-AppConstants.Offline.listingMaxAge)
                try? await OfflineStore.shared?.prune(listingsOlderThan: cutoff)
            }
        }
        // Artwork is decoded into the display's color space, so Core Animation keeps no matched copy.
        if !AppConstants.isRunningTests { DisplayColorSpace.shared.start() }
        NowPlayingBridge.shared.start()
        if !AppConstants.isRunningTests { PlayerShaderWarmUp.start() }
        BocchiSettings.shared.applyPlayerDefaultsOnce(SettingsStore.shared)
        if !AppConstants.isRunningTests {
            #if DEBUG
            // `BOCCHI_NO_TORRENTS=1`: a second copy for checking the UI leaves the torrents (and the
            // launch clean-up of their files) to the copy already running.
            let startsTorrents = ProcessInfo.processInfo.environment["BOCCHI_NO_TORRENTS"] == nil
            #else
            let startsTorrents = true
            #endif
            #if os(iOS)
            // First: a torrent restored starts at once, whatever the network.
            StoredPaths.prepareDownloads()
            if startsTorrents { TorrentRunner.shared.start() }
            #endif
            if startsTorrents { TorrentManager.shared.start() }
            LibraryModel.shared.start()
            PairedDevices.shared.start()
            #if os(iOS)
            // After the torrents' clean-up, and once the Mac is looked for.
            MacLibrary.shared.onChange = { MacCopies.shared.goOn() }
            MacCopies.shared.start()
            #endif
            AppNotifications.shared.setUp()
        }
    }

    // MARK: - Signing in

    enum Fallback: Equatable { case guest, guestKeepingAccount }

    /// What to do at launch when the saved session couldn't be restored: with no account saved
    /// (or a guest), sign in as a guest; with an account saved, stand in as a guest without
    /// replacing it.
    nonisolated static func fallback(saved: ServerSession?) -> Fallback {
        guard let saved, saved.userId != BocchiConstants.guestUserID else { return .guest }
        return .guestKeepingAccount
    }

    /// The saved AniList sign-in, or a guest session: BocchiPlayer always has a server, so browsing
    /// and playing work before signing in.
    static func signIn() {
        let appState = AppState.shared
        guard !appState.isAuthenticated, !AppConstants.isRunningTests else { return }
        #if DEBUG
        // `BOCCHI_SAMPLE_ACCOUNT=<file>`: a made-up account for this launch (`SampleAccount`).
        if let sample = SampleAccount.current {
            appState.useSessionForThisLaunch(kind: .anilist, session: sample.session, token: BocchiConstants.guestToken)
            return
        }
        // `BOCCHI_GUEST=1`: a guest for this launch, so that what plays leaves the AniList account alone.
        if ProcessInfo.processInfo.environment["BOCCHI_GUEST"] != nil {
            appState.useSessionForThisLaunch(kind: .anilist, session: AnimeServer.guestSession, token: BocchiConstants.guestToken)
            return
        }
        #endif
        if !appState.restoreSession() {
            switch fallback(saved: SettingsStore.shared.session) {
            case .guest:
                appState.signIn(kind: .anilist, session: AnimeServer.guestSession, token: BocchiConstants.guestToken)
            case .guestKeepingAccount:
                // The account is saved but its token couldn't be read (the Keychain refused, or
                // the entry is gone). Saving the guest here would replace both for good, so the
                // guest is used for this launch only and the next launch tries again.
                Log.network.error("The saved AniList sign-in's token couldn't be read; browsing as a guest for this launch")
                appState.useSessionForThisLaunch(kind: .anilist, session: AnimeServer.guestSession,
                                                 token: BocchiConstants.guestToken)
                appState.errorMessage = "BocchiPlayer couldn't read your AniList sign-in from the Keychain, so you're browsing as a guest for now. Quit and reopen to try again, or sign in again in Settings › General."
            }
        }
    }

    // MARK: - For development

    /// Development switches, read once the window is up (signed in or not).
    static func runSwitches() {
        #if DEBUG
        let router = BocchiRouter.shared
        // Development: `BOCCHI_OPEN_MAGNET=<magnet> BocchiPlayer` plays it at launch.
        if let magnet = ProcessInfo.processInfo.environment["BOCCHI_OPEN_MAGNET"], !magnet.isEmpty {
            router.play(magnet: magnet)
        }
        #if os(macOS)
        // `BOCCHI_SCROLL_BENCH=1` scrolls the page and logs frame times (`ScrollBenchmark`).
        if ProcessInfo.processInfo.environment["BOCCHI_SCROLL_BENCH"] != nil { ScrollBenchmark.shared.start() }
        // `BOCCHI_PAGE_BENCH=<ids>` opens anime pages and logs how smoothly they slid (`PageBenchmark`).
        if let pages = ProcessInfo.processInfo.environment["BOCCHI_PAGE_BENCH"] { PageBenchmark.shared.start(pages) }
        #endif
        // `BOCCHI_SECTION=schedule` (or a list: `planning`) opens that sidebar page.
        if let name = ProcessInfo.processInfo.environment["BOCCHI_SECTION"],
           let section = BocchiSection(name: name) {
            BocchiNavigation.shared.section = section
        }
        // `BOCCHI_PAIR=<code>` pairs with the device that shows that code, without asking.
        if let code = ProcessInfo.processInfo.environment["BOCCHI_PAIR"], !code.isEmpty {
            Task {
                do { try PairedDevices.shared.join(await PairedDevices.shared.lookUp(code)) } catch { Log.ui.error("BOCCHI_PAIR: \(error.localizedDescription, privacy: .public)") }
            }
        }
        // `BOCCHI_FORCE_ONLINE=1` streams from the Seanime providers this run (the setting is not saved).
        if ProcessInfo.processInfo.environment["BOCCHI_FORCE_ONLINE"] != nil { StreamResolver.forceOnline = true }
        // `BOCCHI_STREAM_PROVIDER=<id>` asks only that streaming provider (enabled or not).
        StreamResolver.onlyProvider = ProcessInfo.processInfo.environment["BOCCHI_STREAM_PROVIDER"]
        // `BOCCHI_ADD_SOURCE=<address>` adds a Seanime provider manifest (or a Shiru source list) first.
        let source = ProcessInfo.processInfo.environment["BOCCHI_ADD_SOURCE"] ?? ""
        // `BOCCHI_PLAY_EPISODE=al:<anilist id>:<episode>` plays that episode through the sources.
        let episode = ProcessInfo.processInfo.environment["BOCCHI_PLAY_EPISODE"].flatMap { AnimeID($0) != nil ? $0 : nil }
        Task {
            if !source.isEmpty {
                do {
                    if let count = try await StreamProviderStore.shared.addIfSeanime(source) {
                        Log.playback.notice("BOCCHI_ADD_SOURCE: added \(count) Seanime provider(s)")
                    } else {
                        _ = try await ExtensionStore.shared.add(source)
                        Log.playback.notice("BOCCHI_ADD_SOURCE: added a torrent source list")
                    }
                } catch {
                    Log.playback.error("BOCCHI_ADD_SOURCE: \(error.localizedDescription, privacy: .public)")
                }
            }
            if let episode { router.play(episodeId: episode) }
            // `BOCCHI_SHOW_ANIME=<anilist id>` opens that anime's page.
            if let id = ProcessInfo.processInfo.environment["BOCCHI_SHOW_ANIME"].flatMap(Int.init) {
                BocchiNavigation.shared.show(mediaId: id)
            }
        }
        // `BOCCHI_PLAY_FILE=<path>` plays a local video, no torrent or source involved.
        // `BOCCHI_MUTE=1` mutes the player (not saved), for measuring runs nobody listens to.
        if ProcessInfo.processInfo.environment["BOCCHI_MUTE"] != nil { AetherPlayer.shared.setMute(true) }
        if var path = ProcessInfo.processInfo.environment["BOCCHI_PLAY_FILE"], !path.isEmpty {
            #if os(iOS)
            // By its name in the app's folder, whose own path changes with each installation.
            if !path.hasPrefix("/") { path = URL.documentsDirectory.appending(path: path).path }
            #endif
            var item = LocalFileID(path: path).item
            var queue: [MediaItem] = []
            // `BOCCHI_PLAY_AS=<series>|<episode>|<title>` names it, between two other episodes.
            if let name = ProcessInfo.processInfo.environment["BOCCHI_PLAY_AS"]?.components(separatedBy: "|"), name.count == 3 {
                (item.kind, item.seriesName, item.episodeNumber, item.title) = (.episode, name[0], Int(name[1]), name[2])
                let others = [-1, 1].map { MediaItem(id: "\(item.id)#\($0)", title: "Episode", kind: .episode) }
                queue = [others[0], item, others[1]]
            }
            // `BOCCHI_PLAY_FROM=<seconds>` starts it there.
            let start = ProcessInfo.processInfo.environment["BOCCHI_PLAY_FROM"].flatMap(Double.init)
            // `BOCCHI_PLAY_DELAY=<seconds>` waits first, so a recording can begin before the video does.
            let delay = ProcessInfo.processInfo.environment["BOCCHI_PLAY_DELAY"].flatMap(Double.init) ?? 0
            Task { [item, queue] in
                try? await Task.sleep(for: .seconds(delay))
                PlaybackManager.shared.startPlayback(item: item, queue: queue, startPositionSeconds: start)
            }
        }
        // `BOCCHI_STOP_AFTER=<seconds>` closes the player then, for measuring what playback leaves behind.
        if let seconds = ProcessInfo.processInfo.environment["BOCCHI_STOP_AFTER"].flatMap(Double.init) {
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                PlaybackManager.shared.stopPlayback()
            }
        }
        #endif
    }
}
