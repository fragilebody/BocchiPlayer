//
//  SidebarView.swift
//  BocchiPlayer
//
//  The sidebar: the pages, the user's lists in a group that folds away, what is on disk,
//  and the account at the bottom.
//

import SwiftUI
import Combine
import KitaCore

struct SidebarView: View {
    @ObservedObject private var navigation = BocchiNavigation.shared
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var watcher = ReleaseWatcher.shared
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @AppStorage("sidebarWatchlistExpanded") private var isWatchlistExpanded = true
    /// The sidebar's own copy of the section, for the same reason as KitaPlayer's.
    @State private var selection: BocchiSection = BocchiNavigation.shared.section
    private let watchlist = WatchlistModel.shared

    var body: some View {
        List(selection: $selection) {
            row(.home)
            row(.search)
            row(.schedule, badge: watcher.unread)
            row(.history)

            if isGuest {
                NavigationLink(value: BocchiSection.watchlist(.current)) {
                    Label("Watchlist", systemImage: "list.bullet.rectangle")
                }
                .tag(BocchiSection.watchlist(.current))
            } else {
                Section("Watchlist", isExpanded: $isWatchlistExpanded) {
                    ForEach(ALListStatus.allCases, id: \.self) { status in
                        row(.watchlist(status), badge: watchlist.counts[status] ?? 0)
                    }
                }
            }

            Section("Downloads") {
                row(.torrents)
                row(.library)
            }
        }
        .listStyle(.sidebar)
        .onChange(of: selection) { _, section in
            if navigation.section != section { navigation.section = section }
        }
        .onChange(of: navigation.section) { _, section in
            if selection != section { selection = section }
            // A list opened from elsewhere (Home's Show All, the View menu) shows where it is.
            if case .watchlist = section { isWatchlistExpanded = true }
        }
        .pinnedBar(edge: .bottom) { SidebarFooter() }
        .task(id: "\(settings.session?.accountKey ?? "")-\(isGuest)-\(navigation.refreshToken)") {
            await watchlist.load(refreshToken: navigation.refreshToken)
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            watchlist.applyKept()
        }
    }

    private func row(_ section: BocchiSection, badge: Int = 0) -> some View {
        NavigationLink(value: section) {
            Label(section.title, systemImage: section.systemImage)
        }
        .badge(badge)
        // The list's selection doesn't see through this function to the link's value (as in KitaPlayer).
        .tag(section)
    }
}

extension View {
    /// Pins a view over an edge of what scrolls here, which fades out beneath it.
    @ViewBuilder
    func pinnedBar(edge: VerticalEdge, @ViewBuilder content: () -> some View) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0) { content().background(.bar) }
        }
    }
}

/// Being offline, and the account: a click offers signing in or out, and Settings.
private struct SidebarFooter: View {
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var reachability = ServerReachability.shared
    @Environment(\.isBrowsingAsGuest) private var isGuest
    @Environment(\.listService) private var service
    @Environment(\.openSettings) private var openSettings
    @State private var auth = AccountSignIn()
    @State private var avatar = SidebarFooter.avatarRequest

    var body: some View {
        VStack(spacing: 8) {
            if reachability.isOffline {
                HStack(spacing: 8) {
                    Label("Offline", systemImage: "wifi.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { reachability.check() }.controlSize(.small)
                }
            }
            Menu {
                if isGuest {
                    SignInButtons(auth: auth) { "Sign In to \($0)…" }
                    EndedSignOutButton(auth: auth)
                } else {
                    Button("Sign Out of \(service.displayName)") { auth.requestSignOut() }
                }
                Divider()
                Button("Settings…") { openSettings() }
            } label: {
                HStack(spacing: 10) {
                    picture
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isGuest ? "Guest" : accountName ?? service.displayName)
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Text(isGuest ? AccountSignIn.ended.map { "\($0.kind.displayName) sign-in ended" } ?? "Not signed in" : service.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("Account")
            .signOutQuestion(auth)
        }
        .padding(12)
        // The picture's address comes with the service's answer about the account.
        .onReceive(NotificationCenter.default.publisher(for: .viewerChanged).receive(on: RunLoop.main)) { _ in
            avatar = Self.avatarRequest
        }
        .onChange(of: appState.serverID, initial: true) { avatar = Self.avatarRequest }
    }

    private var accountName: String? {
        #if DEBUG
        if let sample = SampleAccount.current { return sample.name }
        #endif
        return settings.session?.userName
    }

    private static var avatarRequest: ArtworkRequest? {
        Artwork.avatarRequest(width: AppConstants.Layout.sidebarAvatarSize)
    }

    private var picture: some View {
        let size = AppConstants.Layout.sidebarAvatarSize
        return CachedImage(isGuest ? nil : avatar) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
