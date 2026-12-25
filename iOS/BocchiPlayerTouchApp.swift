//
//  BocchiPlayerTouchApp.swift
//  BocchiPlayer (iOS)
//
//  BocchiPlayer on iPhone and iPad: the Mac app's providers, sources, torrents and player with views of
//  its own.
//

import SwiftUI
import UIKit
import KitaCore

@main
struct BocchiPlayerTouchApp: App {
    @UIApplicationDelegateAdaptor private var delegate: TouchAppDelegate

    init() {
        AppLaunch.setUp()
        ExtensionRuntime.shared.warmUp()
        SaveWhenLeaving.shared.start()
        TouchPlayback.applySettings()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(CardEnvironment())
                .onOpenURL { BocchiRouter.shared.open($0) }
        }
    }
}

final class TouchAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = TouchSceneDelegate.self }
        return configuration
    }
}

/// Says which way the window may be turned: the player turns an iPhone to landscape.
final class TouchSceneDelegate: NSObject, UIWindowSceneDelegate {
    func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
        windowScene.traitCollection.userInterfaceIdiom == .phone ? TouchPlayerPresenter.shared.orientations : .all
    }
}

/// The app's one window: the pages, and the video over them while something plays.
struct RootView: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var picker = TorrentPickerPresenter.shared
    @ObservedObject private var streamPicker = StreamPickerPresenter.shared
    @ObservedObject private var router = BocchiRouter.shared
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            // Stays under the player, so the pages are as they were left.
            TouchTabs(navigation: .shared)
                .accessibilityHidden(appState.isPresentingPlayer)

            Color.black
                .ignoresSafeArea()
                .opacity(appState.isPresentingPlayer ? 1 : 0)
                .allowsHitTesting(appState.isPresentingPlayer)

            // Always there, so the picture has somewhere to go the moment something plays.
            VideoSurfaceView(player: AetherPlayer.shared, isActive: appState.isPresentingPlayer)
                .allowsHitTesting(false)
                .ignoresSafeArea()

            if appState.isPresentingPlayer { TouchPlayerView() }
        }
        // Over the player too, which is already open while its torrent is chosen.
        .sheet(item: $picker.request, onDismiss: picker.sheetClosed) { request in
            TouchTorrentPicker(request: request)
        }
        .sheet(item: $streamPicker.request) { TouchStreamPicker(request: $0) }
        .sheet(isPresented: $router.isShowingOpenMagnet) { TouchMagnetSheet() }
        .sheet(item: $router.choosingAnime) { TouchChooseAnime(file: $0) }
        .preferredColorScheme(settings.appearance == .automatic ? nil : settings.appearance == .dark ? .dark : .light)
        .overlay(alignment: .bottom) {
            if picker.isSearching {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Searching sources…")
                }
                .font(.subheadline)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(in: .capsule)
                .padding(.bottom, 72)
            }
        }
        .onChange(of: displayScale, initial: true) { _, scale in Artwork.displayScale = scale }
        .task {
            AppLaunch.signIn()
            #if DEBUG
            ProbeSwitches.prepare()
            AppLaunch.runSwitches()
            await ProbeSwitches.run()
            #endif
        }
        .modifier(ErrorAlert(isOnTop: !TouchNavigation.shared.isShowingSettings))
        .modifier(MobileDataQuestion())
    }
}

/// Closes a sheet once something plays, such as a magnet link from Safari: the player is below it.
struct ClosesForPlayer: ViewModifier {
    @ObservedObject private var appState = AppState.shared
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.onChange(of: appState.isPresentingPlayer) { if appState.isPresentingPlayer { dismiss() } }
    }
}

private struct MobileDataQuestion: ViewModifier {
    private let mobileData = MobileData.shared
    @State private var isShown = false

    func body(content: Content) -> some View {
        // Closing it is an answer too, which the buttons give.
        content.alert("Use mobile data?", isPresented: $isShown) {
            Button("Use Mobile Data") { mobileData.answer(.once) }
            Button("Always Use It") { mobileData.answer(.always) }
            Button("Cancel", role: .cancel) { mobileData.answer(.no) }
        } message: {
            Text("You're not on Wi-Fi. An episode from a torrent is often more than 1 GB. What you keep on disk waits for Wi-Fi.")
        }
        .task(id: mobileData.question) {
            // One asked for while a sheet is open, or still closing, would never appear.
            while mobileData.question != nil, Self.isCovered {
                guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
            }
            isShown = mobileData.question != nil
        }
    }

    private static var isCovered: Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return window?.rootViewController?.presentedViewController != nil
    }
}

/// Says what went wrong anywhere in the app.
struct ErrorAlert: ViewModifier {
    /// A page under a sheet can't show an alert; the sheet does then.
    var isOnTop = true
    @ObservedObject private var appState = AppState.shared

    func body(content: Content) -> some View {
        content.alert("BocchiPlayer", isPresented: Binding(get: { isOnTop && appState.errorMessage != nil },
                                                           set: { if !$0, isOnTop { appState.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(appState.errorMessage ?? "")
        }
    }
}
