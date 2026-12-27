//
//  AniListAuth.swift
//  BocchiPlayer
//
//  What AniList's sign-in page hands back. It is an implicit-grant OAuth page, which redirects to
//  bocchiplayer://auth#access_token=… The token lasts a year.
//

import Foundation

nonisolated enum AniListAuth {
    /// The access token in `bocchiplayer://auth#access_token=…&token_type=Bearer&expires_in=…`.
    static func token(from url: URL) -> String? {
        let fragment = url.fragment ?? URLComponents(url: url, resolvingAgainstBaseURL: false)?.query ?? ""
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == "access_token" { return String(kv[1]).removingPercentEncoding ?? String(kv[1]) }
        }
        return nil
    }
}
