//
//  UncachedSession.swift
//  BocchiPlayer
//

import Foundation

nonisolated extension URLSession {
    /// For services whose answers the app keeps itself (TMDB, ani.zip), by its own rules. macOS's cache
    /// under it answered with what it had: TMDB allows that for up to eight hours, so an episode's new
    /// title was asked for every quarter of an hour and the old answer came back.
    static let uncached: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()
}
