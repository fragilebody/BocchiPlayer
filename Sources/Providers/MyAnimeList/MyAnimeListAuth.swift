//
//  MyAnimeListAuth.swift
//  BocchiPlayer
//
//  One request to sign in to MyAnimeList: OAuth's authorization code grant with PKCE, of which it takes only
//  the "plain" method. Its page redirects to bocchiplayer://mal-auth?code=…&state=…
//  https://myanimelist.net/apiconfig/references/authorization
//

import AuthenticationServices
import Foundation

nonisolated struct MyAnimeListAuth {
    /// Proves that whoever trades the code in is who asked for it. New for every request.
    let verifier = Self.random(length: 128)
    /// Comes back with the answer to this request, and no other's.
    let state = Self.random(length: 32)

    enum Failure: LocalizedError {
        case otherRequest
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .otherRequest: "The answer wasn't to this sign-in. Try again."
            case .refused(let reason): "MyAnimeList refused it (\(reason))."
            }
        }
    }

    var url: URL {
        BocchiConstants.MyAnimeList.authorize.appending(queryItems: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: BocchiConstants.MyAnimeList.clientID),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "redirect_uri", value: BocchiConstants.MyAnimeList.redirectURL.absoluteString),
            URLQueryItem(name: "code_challenge", value: verifier),
            URLQueryItem(name: "code_challenge_method", value: "plain"),
        ])
    }

    /// The code in the redirect; nil when there is none.
    func code(from redirect: URL) throws -> String? {
        let items = URLComponents(url: redirect, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard redirect.host() == BocchiConstants.MyAnimeList.redirectURL.host(), value("state") == state else { throw Failure.otherRequest }
        if let error = value("error") {
            // The user chose "Cancel" there.
            if error == "access_denied" { throw ASWebAuthenticationSessionError(.canceledLogin) }
            throw Failure.refused(error)
        }
        return value("code")
    }

    /// Letters and digits from the system's secure random numbers.
    private static func random(length: Int) -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<length).map { _ in characters.randomElement()! })
    }
}
