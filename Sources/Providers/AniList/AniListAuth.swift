//
//  AniListAuth.swift
//  BocchiPlayer
//
//  Signing in to AniList: its implicit-grant OAuth page in a browser sheet, which redirects to
//  bocchiplayer://auth#access_token=… The token lasts a year.
//

import AuthenticationServices
import Foundation
import KitaCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class AniListAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    enum AuthError: LocalizedError {
        case noToken
        var errorDescription: String? { "AniList did not hand back a sign-in." }
    }

    /// Asks the user to sign in, then signs `appState` in with their account.
    func signIn(appState: AppState = .shared) async throws {
        let token = try await authorize()
        let client = AniListClient.shared
        client.token = token
        let viewer = try await client.viewer()
        AnimeCatalog.shared.viewer = viewer
        BocchiSettings.shared.syncScoreFormat(from: viewer)
        let session = ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site,
                                    userId: String(viewer.id), userName: viewer.name)
        appState.signIn(kind: .anilist, session: session, token: token)
    }

    /// `signIn`, with a failure shown the app's usual way. Closing the sign-in window isn't one.
    func signInReportingErrors(appState: AppState = .shared) async {
        do {
            try await signIn(appState: appState)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
        } catch {
            appState.errorMessage = "Couldn't sign in to AniList: \(error.localizedDescription)"
        }
    }

    /// Signs out of AniList and carries on as a guest.
    func signOut(appState: AppState = .shared) {
        appState.logout()
        appState.signIn(kind: .anilist, session: AnimeServer.guestSession, token: BocchiConstants.guestToken)
    }

    private func authorize() async throws -> String {
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: BocchiConstants.AniList.authorizeURL,
                                                     callbackURLScheme: BocchiConstants.AniList.callbackScheme) { url, error in
                if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? AuthError.noToken) }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            session.start()
        }
        session = nil
        guard let token = Self.token(from: url) else { throw AuthError.noToken }
        return token
    }

    /// The access token in `bocchiplayer://auth#access_token=…&token_type=Bearer&expires_in=…`.
    nonisolated static func token(from url: URL) -> String? {
        let fragment = url.fragment ?? URLComponents(url: url, resolvingAgainstBaseURL: false)?.query ?? ""
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == "access_token" { return String(kv[1]).removingPercentEncoding ?? String(kv[1]) }
        }
        return nil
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
}
