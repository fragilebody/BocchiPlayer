//
//  AnimeParts.swift
//  BocchiPlayer
//
//  Small views that the Mac's pages and the iPhone's both show.
//

import SwiftUI
import KitaCore

/// An anime's cover image, its color behind it while it loads.
struct AnimeCover: View {
    let media: ALMedia
    /// In pixels.
    var width = Int(AppConstants.Images.posterWidth) * 2

    var body: some View {
        let placeholder = Rectangle().fill(Color(hex: media.coverImage?.color) ?? Color.secondary.opacity(0.15))
        CachedImage(Self.request(media, width: width)) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(2 / 3, contentMode: .fill)
            } else {
                placeholder.overlay(Image(systemName: "film").font(.title2).foregroundStyle(.secondary))
            }
        }
    }

    static func request(_ media: ALMedia, width: Int = Int(AppConstants.Images.posterWidth) * 2) -> ArtworkRequest? {
        AnimeArtwork.request(id: media.id, kind: "cover", url: media.coverImage?.best, width: width)
    }
}

/// One button for every service there is an account of.
struct SignInButtons: View {
    let auth: AccountSignIn
    let title: (String) -> String

    var body: some View {
        ForEach(AccountSignIn.services) { service in
            Button(title(service.displayName)) { Task { await auth.signInReportingErrors(to: service) } }
        }
    }
}

/// Signing out of an account whose service has ended the sign-in, which is saved until then.
struct EndedSignOutButton: View {
    let auth: AccountSignIn
    @ObservedObject private var settings = SettingsStore.shared

    var body: some View {
        if let ended = AccountSignIn.ended {
            Button("Sign Out of \(ended.kind.displayName)", role: .destructive) { auth.requestSignOut() }
        }
    }
}

/// In place of the lists while nobody is signed in.
struct SignInPrompt: View {
    let auth: AccountSignIn

    var body: some View {
        let services = AccountSignIn.services
        let names = services.map(\.displayName).formatted(.list(type: .or))
        ContentUnavailableView {
            Label("Sign In to \(names)", systemImage: "person.crop.circle.badge.plus")
        } description: {
            Text("Your lists and progress live on \(names). Sign in to see them here and keep them up to date as you watch.")
        } actions: {
            SignInButtons(auth: auth) { services.count == 1 ? "Sign In…" : "Sign In to \($0)…" }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// The lists as menu items, with a checkmark on the one the anime is in.
struct ListStatusPicker: View {
    let media: ALMedia

    var body: some View {
        Picker("Status", selection: Binding(get: { media.mediaListEntry?.status },
                                            set: { status in if let status { ListActions.setStatus(status, for: media) } })) {
            ForEach(ALListStatus.allCases, id: \.self) { Text($0.label).tag(ALListStatus?.some($0)) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

struct NotYetAiredNote: View {
    let media: ALMedia

    var body: some View {
        Label {
            if let next = media.nextAiringEpisode, let at = next.airingAt {
                Text("Episode \(next.episode) airs \(Date(timeIntervalSince1970: TimeInterval(at)).formatted(.relative(presentation: .named))).")
            } else {
                Text("Nothing has aired yet.")
            }
        } icon: {
            Image(systemName: "clock")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}
