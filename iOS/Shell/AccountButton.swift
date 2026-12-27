//
//  AccountButton.swift
//  BocchiPlayer (iOS)
//
//  The user's picture on Home, which opens the settings.
//

import Combine
import SwiftUI
import KitaCore

struct AccountButton: View {
    var body: some View {
        Button { TouchNavigation.shared.isShowingSettings = true } label: { AccountPicture(size: 30) }
            .accessibilityLabel("Account and Settings")
    }
}

struct AccountPicture: View {
    let size: CGFloat
    @ObservedObject private var appState = AppState.shared
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @State private var request: ArtworkRequest?

    var body: some View {
        CachedImage(isGuest ? nil : request) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        // The picture's address comes with the service's answer about the account.
        .onReceive(NotificationCenter.default.publisher(for: .viewerChanged).receive(on: RunLoop.main)) { _ in ask() }
        .onChange(of: appState.serverID, initial: true) { ask() }
    }

    private func ask() { request = Artwork.avatarRequest(width: size) }
}
