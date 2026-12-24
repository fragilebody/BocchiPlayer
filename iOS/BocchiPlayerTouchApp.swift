//
//  BocchiPlayerTouchApp.swift
//  BocchiPlayer (iOS)
//
//  BocchiPlayer on iPhone and iPad: the Mac app's providers, sources, torrents and player with views of
//  its own.
//

import SwiftUI
import KitaCore

@main
struct BocchiPlayerTouchApp: App {
    init() {
        AppLaunch.setUp()
        ExtensionRuntime.shared.warmUp()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(CardEnvironment())
                .onOpenURL { BocchiRouter.shared.open($0) }
        }
    }
}

/// The app's one window: the pages, and the video over them while something plays.
struct RootView: View {
    @ObservedObject private var appState = AppState.shared
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            if !appState.isPresentingPlayer { ProbeView() }

            Color.black
                .ignoresSafeArea()
                .opacity(appState.isPresentingPlayer ? 1 : 0)
                .allowsHitTesting(appState.isPresentingPlayer)

            // Always there, so the picture has somewhere to go the moment something plays.
            VideoSurfaceView(player: AetherPlayer.shared, isActive: appState.isPresentingPlayer)
                .allowsHitTesting(false)
                .ignoresSafeArea()

            if appState.isPresentingPlayer { ProbeControls() }
        }
        .onChange(of: displayScale, initial: true) { _, scale in Artwork.displayScale = scale }
        .task {
            AppLaunch.signIn()
            AppLaunch.runSwitches()
        }
        .alert("BocchiPlayer", isPresented: Binding(get: { appState.errorMessage != nil },
                                                    set: { if !$0 { appState.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(appState.errorMessage ?? "")
        }
    }
}
