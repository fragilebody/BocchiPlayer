//
//  BocchiPlayerApp.swift
//  BocchiPlayer
//
//  Anime from AniList, streamed over BitTorrent, played with KitaPlayer's player.
//

import SwiftUI
import os
import KitaCore
import TorrentKit

@main
struct BocchiPlayerApp: App {
    @StateObject private var appState = AppState.shared
    @StateObject private var settings = SettingsStore.shared
    @StateObject private var router = BocchiRouter.shared
    @NSApplicationDelegateAdaptor private var appDelegate: BocchiAppDelegate

    init() {
        // The provider this app signs in to; servers are only made at sign-in, after this.
        ServerRegistry.register(.anilist) { AnimeServer() }
        // First, so the engine's lines from launch on reach its log file.
        BocchiDiagnostics.install()
        PlaybackOrigin.install()
        FullRateScrolling.install()
        // No window tabs: macOS adds a tab bar and its menu items ("Show Tab Bar", "Show All Tabs") by itself.
        NSWindow.allowsAutomaticWindowTabbing = false
        #if DEBUG
        // `KITA_CACHE=<folder>` (`AppConstants.Offline`) also for macOS's cache, which Clear Cache empties.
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
            if startsTorrents { TorrentManager.shared.start() }
            LibraryModel.shared.start()
            AppNotifications.shared.setUp()
            ReleaseWatcher.shared.start()
            AppUpdater.shared.start()
            ExtensionRuntime.shared.warmUp()
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .modifier(CardEnvironment())
                .onAppear {
                    signInAtLaunch()
                    runLaunchSwitches()
                }
                .onOpenURL { url in router.open(url) }
        }
        .windowToolbarStyle(.unified)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    AppUpdater.shared.checkForUpdates(userInitiated: true)
                }
            }
            SidebarCommands()
            CommandGroup(before: .sidebar) {
                Button("Refresh") { BocchiNavigation.shared.refresh() }
                    .keyboardShortcut("r", modifiers: [.command])
                Divider()
                PageCommands(isEnabled: !appState.isPresentingPlayer)
                Divider()
            }
            CommandGroup(after: .textEditing) {
                Button("Find…") { BocchiNavigation.shared.find() }
                    .keyboardShortcut("f", modifiers: [.command])
                    .disabled(appState.isPresentingPlayer)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Magnet Link…") { router.isShowingOpenMagnet = true }
                    .keyboardShortcut("o", modifiers: [.command])
                Divider()
                Button("Add to Library…") { LibraryActions.add() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(appState.isPresentingPlayer)
                Button("Library Folders…") { router.isShowingLibraryFolders = true }
                    .disabled(appState.isPresentingPlayer)
            }
            PlaybackCommands(appState: appState, settings: settings,
                             chapterList: AetherPlayer.shared.chapterList)
            VideoCommands(appState: appState, settings: settings)
            AudioCommands(appState: appState, settings: settings, tracks: AetherPlayer.shared.trackMenu)
            SubtitleCommands(appState: appState, tracks: AetherPlayer.shared.trackMenu)
            DiagnosticsCommands(settings: settings)
        }

        Settings {
            BocchiSettingsView()
        }
    }

    /// The saved AniList sign-in, or a guest session: BocchiPlayer always has a server, so browsing
    /// and playing work before signing in.
    enum LaunchFallback: Equatable { case guest, guestKeepingAccount }

    /// What to do at launch when the saved session couldn't be restored: with no account saved
    /// (or a guest), sign in as a guest; with an account saved, stand in as a guest without
    /// replacing it.
    nonisolated static func launchFallback(saved: ServerSession?) -> LaunchFallback {
        guard let saved, saved.userId != BocchiConstants.guestUserID else { return .guest }
        return .guestKeepingAccount
    }

    private func signInAtLaunch() {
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
            switch Self.launchFallback(saved: SettingsStore.shared.session) {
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

    /// Development switches, read once the window is up (signed in or not).
    private func runLaunchSwitches() {
        #if DEBUG
        // Development: `BOCCHI_OPEN_MAGNET=<magnet> BocchiPlayer` plays it at launch.
        if let magnet = ProcessInfo.processInfo.environment["BOCCHI_OPEN_MAGNET"], !magnet.isEmpty {
            router.play(magnet: magnet)
        }
        // `BOCCHI_PLAY_EPISODE=al:<anilist id>:<episode>` plays that episode through the sources.
        // `BOCCHI_SCROLL_BENCH=1` scrolls the page and logs frame times (`ScrollBenchmark`).
        if ProcessInfo.processInfo.environment["BOCCHI_SCROLL_BENCH"] != nil { ScrollBenchmark.shared.start() }
        // `BOCCHI_PAGE_BENCH=<ids>` opens anime pages and logs how smoothly they slid (`PageBenchmark`).
        if let pages = ProcessInfo.processInfo.environment["BOCCHI_PAGE_BENCH"] { PageBenchmark.shared.start(pages) }
        // `BOCCHI_SECTION=schedule` (or a list: `planning`) opens that sidebar page.
        if let name = ProcessInfo.processInfo.environment["BOCCHI_SECTION"],
           let section = BocchiSection(name: name) {
            BocchiNavigation.shared.section = section
        }
        // `BOCCHI_FORCE_ONLINE=1` streams from the Seanime providers this run (the setting is not saved).
        if ProcessInfo.processInfo.environment["BOCCHI_FORCE_ONLINE"] != nil { StreamResolver.forceOnline = true }
        // `BOCCHI_STREAM_PROVIDER=<id>` asks only that streaming provider (enabled or not).
        StreamResolver.onlyProvider = ProcessInfo.processInfo.environment["BOCCHI_STREAM_PROVIDER"]
        // `BOCCHI_ADD_SOURCE=<address>` adds a Seanime provider manifest (or a Shiru source list) first.
        let source = ProcessInfo.processInfo.environment["BOCCHI_ADD_SOURCE"] ?? ""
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
        if let path = ProcessInfo.processInfo.environment["BOCCHI_PLAY_FILE"], !path.isEmpty {
            PlaybackManager.shared.startPlayback(item: LocalFileID(path: path).item)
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

/// The sidebar's pages in the View menu.
private struct PageCommands: View {
    let isEnabled: Bool

    var body: some View {
        Group {
            page(.home, "1")
            page(.search, "2")
            page(.schedule, "3")
            page(.history, "y")
            Menu("Watchlist") {
                page(.watchlist(.current), "4")
                ForEach(BocchiSection.watchlists.dropFirst()) { section in
                    Button(section.title) { BocchiNavigation.shared.go(to: section) }
                }
            }
            page(.torrents, "5")
            page(.library, "6")
        }
        .disabled(!isEnabled)
    }

    private func page(_ section: BocchiSection, _ key: KeyEquivalent) -> some View {
        Button(section.title) { BocchiNavigation.shared.go(to: section) }
            .keyboardShortcut(key, modifiers: [.command])
    }
}

final class BocchiAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        AppAppearance.follow(.shared)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Where the episode playing was left, if it hasn't been written yet.
        WatchHistory.shared.flush()
        // libtorrent says goodbye to trackers and writes what it has; off the main thread.
        Task { @MainActor in
            await TorrentManager.shared.saveAll()
            TorrentService.shared.engine.shutdown()
            await MainActor.run { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
}
