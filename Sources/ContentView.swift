//
//  ContentView.swift
//  BocchiPlayer
//
//  The window: the video surface, the library over it while nothing plays, and the player's
//  controls over the video while it does. The same layering as KitaPlayer's.
//

import SwiftUI
import KitaCore

struct ContentView: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var windowSizer = PlayerWindowSizer.shared
    @ObservedObject var router = BocchiRouter.shared
    @ObservedObject var picker = TorrentPickerPresenter.shared
    @ObservedObject var streamPicker = StreamPickerPresenter.shared

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
                .opacity(appState.isPresentingPlayer ? 1 : 0)

            VideoSurfaceView(player: AetherPlayer.shared, isActive: appState.isPresentingPlayer)
                .opacity(appState.isPresentingPlayer ? 1 : 0)
                .allowsHitTesting(false)
                .ignoresSafeArea()

            if appState.isAuthenticated && !appState.isPresentingPlayer {
                MainView()
            }

            if appState.isPresentingPlayer {
                PlayerContainerView()
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .animation(.easeInOut(duration: AppConstants.Animation.standard), value: appState.isPresentingPlayer)
        .frame(minWidth: windowSizer.usesPlayerMinimum ? AppConstants.Layout.playerWindowMinWidth : AppConstants.Layout.windowMinWidth,
               minHeight: windowSizer.usesPlayerMinimum ? AppConstants.Layout.playerWindowMinHeight : AppConstants.Layout.windowMinHeight)
        .background(PlayerWindowAccessor())
        .sheet(isPresented: $router.isShowingOpenMagnet) {
            OpenMagnetSheet()
        }
        .sheet(isPresented: $router.isShowingLibraryFolders) {
            LibraryFoldersSheet()
        }
        .sheet(item: $router.choosingAnime) { file in
            ChooseAnimeSheet(file: file)
        }
        .sheet(item: $picker.request, onDismiss: { picker.finish(nil) }) { request in
            TorrentPickerSheet(request: request)
        }
        .sheet(item: $streamPicker.request) { request in
            StreamPickerSheet(request: request)
        }
        .overlay(alignment: .bottom) {
            if picker.isSearching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Searching sources…")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .adaptiveGlass(in: Capsule())
                .padding(.bottom, 24)
            }
        }
        .alert("Error", isPresented: Binding(
            get: { appState.errorMessage != nil },
            set: { if !$0 { appState.errorMessage = nil } }
        )) {
            Button("OK") { appState.errorMessage = nil }
        } message: {
            if let message = appState.errorMessage { Text(message) }
        }
    }
}
