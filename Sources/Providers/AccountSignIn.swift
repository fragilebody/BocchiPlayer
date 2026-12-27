//
//  AccountSignIn.swift
//  BocchiPlayer
//
//  Signing in to the service that keeps the user's list, AniList or MyAnimeList, on its own page in a
//  browser sheet. One account at a time: signing out comes before signing in to the other.
//

import AuthenticationServices
import Foundation
import SwiftUI
import os
import KitaCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
@Observable
final class AccountSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    @ObservationIgnored private var session: ASWebAuthenticationSession?
    /// Signing out would forget changes that wait to be sent: the user is asked first (`signOutQuestion`).
    var isAskingToSignOut = false

    /// The services there are to choose from.
    static var services: [ServerKind] { BocchiConstants.MyAnimeList.isOffered ? [.anilist, .myAnimeList] : [.anilist] }

    enum AuthError: LocalizedError {
        case noAnswer(ServerKind)
        var errorDescription: String? {
            switch self {
            case .noAnswer(let service): "\(service.displayName) did not hand back a sign-in."
            }
        }
    }

    /// Asks the user to sign in, then signs the app in with their account.
    func signIn(to service: ServerKind) async throws {
        if service == .myAnimeList {
            try await signInToMyAnimeList()
        } else {
            try await signInToAniList()
        }
    }

    /// `signIn`, with a failure shown the app's usual way. Closing the sign-in window isn't one.
    func signInReportingErrors(to service: ServerKind) async {
        do {
            try await signIn(to: service)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
        } catch {
            AppState.shared.errorMessage = "Couldn't sign in to \(service.displayName): \(error.localizedDescription)"
        }
    }

    /// `signOut`, but asking first when that would lose changes MyAnimeList hasn't got yet.
    func requestSignOut() {
        guard let saved = SettingsStore.shared.session, saved.kind == .myAnimeList else { return signOut() }
        Task {
            let waiting = (try? await OfflineStore.shared?.pending(account: saved.accountKey)) ?? []
            if waiting.isEmpty { signOut() } else { isAskingToSignOut = true }
        }
    }

    /// Signs out and carries on as a guest.
    func signOut() {
        Self.endedAccount = nil
        AppState.shared.logout()
        AppState.shared.signIn(kind: .anilist, session: AnimeServer.guestSession, token: BocchiConstants.guestToken)
    }

    private func signInToAniList() async throws {
        let answer = try await open(BocchiConstants.AniList.authorizeURL, of: .anilist)
        guard let token = AniListAuth.token(from: answer) else { throw AuthError.noAnswer(.anilist) }
        let client = AniListClient.shared
        client.token = token
        let viewer = try await client.viewer()
        AnimeCatalog.shared.viewer = viewer
        BocchiSettings.shared.syncScoreFormat(from: viewer)
        let session = ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site,
                                    userId: String(viewer.id), userName: viewer.name)
        AppState.shared.signIn(kind: .anilist, session: session, token: token)
    }

    private func signInToMyAnimeList() async throws {
        let request = MyAnimeListAuth()
        let answer = try await open(request.url, of: .myAnimeList)
        guard let code = try request.code(from: answer) else { throw AuthError.noAnswer(.myAnimeList) }
        let tokens = try await MyAnimeListClient.tokens(code: code, verifier: request.verifier)
        let viewer = try await MyAnimeListClient(tokens: tokens).viewer()
        BocchiSettings.shared.syncScoreFormat(from: viewer)
        let session = ServerSession(kind: .myAnimeList, serverURL: BocchiConstants.MyAnimeList.site,
                                    userId: String(viewer.id), userName: viewer.name)
        Self.endedAccount = nil
        AppState.shared.signIn(kind: .myAnimeList, session: session, token: tokens.stored)
        AnimeCatalog.shared.viewer = viewer
    }

    private func open(_ page: URL, of service: ServerKind) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: page, callbackURLScheme: BocchiConstants.AniList.callbackScheme) { url, error in
                if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? AuthError.noAnswer(service)) }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            session.start()
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(macOS)
            NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? NSWindow()
            #else
            UIApplication.shared.appWindow! // the button to sign in is in it
            #endif
        }
    }

    // MARK: - Keeping a MyAnimeList sign-in

    /// The client of a saved MyAnimeList account, which keeps its tokens as they are renewed.
    nonisolated static func myAnimeListClient(of session: ServerSession, token: String) -> MyAnimeListClient {
        MyAnimeListClient(tokens: MyAnimeListTokens(stored: token) ?? .none, renewed: { tokens in
            Task { @MainActor in
                // Not over another account's: they signed out meanwhile.
                guard SettingsStore.shared.session == session else { return }
                SettingsStore.shared.accessToken = tokens.stored
            }
        }, ended: {
            Task { @MainActor in signInEnded(session) }
        })
    }

    /// The saved account whose sign-in its service has ended (`ServerSession.accountKey`), across launches.
    private static var endedAccount: String? {
        get { UserDefaults.standard.string(forKey: "EndedSignIn") }
        set { UserDefaults.standard.set(newValue, forKey: "EndedSignIn") }
    }

    /// The saved account that has to sign in again, while the app goes on as a guest. It can be signed out of too.
    static var ended: ServerSession? { ended(saved: SettingsStore.shared.session, endedAccount: endedAccount) }

    nonisolated static func ended(saved: ServerSession?, endedAccount: String?) -> ServerSession? {
        saved.flatMap { $0.accountKey == endedAccount ? $0 : nil }
    }

    /// For Settings.
    static func endedNote(_ session: ServerSession) -> String {
        "\(session.kind.displayName) has ended your sign-in as \(session.userName). Sign in again to see your lists. Watched episodes that couldn't be sent yet are sent then."
    }

    /// MyAnimeList no longer takes the sign-in: its refresh token lasts a month. Browsing goes on as a guest; the
    /// account stays saved, with the changes that wait to be sent to it, until the user signs in again or out.
    /// They are told once.
    private static func signInEnded(_ session: ServerSession) {
        let appState = AppState.shared
        guard SettingsStore.shared.session == session, !appState.isBrowsingAsGuest else { return }
        endedAccount = session.accountKey
        AnimeCatalog.shared.signInEnded(ALViewer.account(session.kind, session.userId))
        appState.useSessionForThisLaunch(kind: .anilist, session: AnimeServer.guestSession, token: BocchiConstants.guestToken)
        appState.errorMessage = "MyAnimeList has ended your sign-in, so you're browsing as a guest for now. Sign in again in Settings. Watched episodes that couldn't be sent to your list yet are sent then."
    }
}

extension View {
    /// Asks before signing out loses changes that wait to be sent (`AccountSignIn.requestSignOut`).
    func signOutQuestion(_ auth: AccountSignIn) -> some View {
        @Bindable var auth = auth
        return alert("Sign Out of MyAnimeList?", isPresented: $auth.isAskingToSignOut) {
            Button("Sign Out", role: .destructive) { auth.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Some changes haven't been sent to your list yet, such as episodes you watched. Signing out forgets them.")
        }
    }
}

extension AppState {
    /// The service of the signed-in account; AniList for a guest.
    var listService: ServerKind { isBrowsingAsGuest ? .anilist : server?.kind ?? .anilist }
}
