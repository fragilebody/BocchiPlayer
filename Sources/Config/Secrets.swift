//
//  Secrets.swift
//  BocchiPlayer
//
//  What the app knows but its public code doesn't: `Secrets.plist`, which is kept out of git
//  (see `Support/Secrets.example.plist`).
//

import Foundation

nonisolated enum Secrets {
    static var tmdbToken: String? { value("TMDBReadAccessToken") }
    /// The https address of the server that finds backdrops, without a query.
    static var backdropServer: String? { value("BackdropServer") }

    /// Not for the log: the credentials, and the server's name.
    static var hidden: [String] {
        [tmdbToken, backdropServer, backdropServer.flatMap { URL(string: $0)?.host() }].compactMap { $0 }
    }

    private static func value(_ key: String) -> String? {
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
              let value = (NSDictionary(contentsOf: url)?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}
