//
//  BocchiPlayerApp.swift
//  BocchiPlayer
//
//  Anime from AniList, streamed over BitTorrent, played with KitaPlayer's player.
//

import SwiftUI
import KitaCore
import TorrentKit

@main
struct BocchiPlayerApp: App {
    @StateObject private var appState = AppState.shared
    @StateObject private var settings = SettingsStore.shared
    @StateObject private var router = BocchiRouter.shared
    @NSApplicationDelegateAdaptor private var appDelegate: BocchiAppDelegate

    init() {
        AppLaunch.setUp()
        FullRateScrolling.install()
        // No window tabs: macOS adds a tab bar and its menu items ("Show Tab Bar", "Show All Tabs") by itself.
        NSWindow.allowsAutomaticWindowTabbing = false
        if !AppConstants.isRunningTests {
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
                    AppLaunch.signIn()
                    AppLaunch.runSwitches()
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
            // For the user's other devices.
            async let synced: Void = PairedDevices.shared.sync(atMost: .seconds(2))
            await TorrentManager.shared.saveAll()
            await synced
            TorrentService.shared.engine.shutdown()
            await MainActor.run { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
}
