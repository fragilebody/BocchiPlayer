//
//  SeanimeBridge.swift
//  BocchiPlayer
//
//  The native side of what Seanime providers call: `fetch` (Seanime's version, with `timeout`,
//  `redirect` and cookies in the answer), `console`, and ChromeDP. Registered on the extension page
//  that `ExtensionRuntime` keeps.
//

import Foundation
import WebKit
import os
import KitaCore

/// Answers the page's `bocchiSeanimeFetch`, `bocchiLog` and `bocchiChrome` messages.
final class SeanimeBridgeHandler: NSObject, WKScriptMessageHandlerWithReply {
    static let names = ["bocchiSeanimeFetch", "bocchiLog", "bocchiChrome"]

    static func install(on controller: WKUserContentController) {
        let handler = SeanimeBridgeHandler()
        for name in names { controller.addScriptMessageHandler(handler, contentWorld: .page, name: name) }
    }

    @MainActor
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let body = message.body as? [String: Any] ?? [:]
        switch message.name {
        case "bocchiSeanimeFetch":
            let isTorrentSource = SeanimeRuntime.shared.isTorrentSource(body["ext"] as? String ?? "")
            return (await SeanimeFetch.perform(body, forTorrents: isTorrentSource), nil)
        case "bocchiLog":
            let ext = body["ext"] as? String ?? "?"
            let text = body["text"] as? String ?? ""
            switch body["level"] as? String {
            case "error": Log.playback.error("[\(ext, privacy: .public)] \(text, privacy: .public)")
            case "warn": Log.playback.notice("[\(ext, privacy: .public)] warning: \(text, privacy: .public)")
            default: Log.playback.notice("[\(ext, privacy: .public)] \(text, privacy: .public)")
            }
            return (nil, nil)
        case "bocchiChrome":
            return (await ChromeDPHost.shared.handle(body), nil)
        default:
            return (nil, "Unknown bridge")
        }
    }
}

/// Seanime's `fetch`: each request is made here with URLSession, on a session of its own whose
/// cookies stay in memory, shared by every provider for the app's run.
nonisolated enum SeanimeFetch {
    static let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Replaceable by tests (a session with a stub protocol).
    nonisolated(unsafe) static var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    /// `body`: url, method, headers, body (base64), timeout (seconds), redirect (follow, manual, error).
    nonisolated static func perform(_ body: [String: Any], forTorrents: Bool = false) async -> [String: Any] {
        guard let string = body["url"] as? String, let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return ["error": "Only http and https can be fetched: \(body["url"] as? String ?? "")"]
        }
        let timeout = (body["timeout"] as? Double).map { max(1, min($0, 120)) } ?? 35
        var request = URLRequest(url: url, timeoutInterval: forTorrents ? TorrentSourceTimeout.request(asking: timeout) : timeout)
        request.httpMethod = (body["method"] as? String ?? "GET").uppercased()
        for (key, value) in body["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: key) }
        if request.value(forHTTPHeaderField: "User-Agent") == nil { request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent") }
        if let b64 = body["body"] as? String { request.httpBody = Data(base64Encoded: b64) }
        let redirect = body["redirect"] as? String ?? "follow"
        let delegate = SeanimeRedirectPolicy(mode: redirect)
        do {
            let (data, response) = try await session.data(for: request, delegate: delegate)
            if delegate.refused { return ["error": "redirect mode error: received redirect to \(delegate.target ?? "")"] }
            let http = response as? HTTPURLResponse
            return answer(data: data, response: http, requested: url)
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    nonisolated static func answer(data: Data, response http: HTTPURLResponse?, requested url: URL) -> [String: Any] {
        var headers: [String: String] = [:]
        var raw: [String: [String]] = [:]
        for (k, v) in http?.allHeaderFields ?? [:] {
            let key = canonicalHeaderKey(String(describing: k))
            let value = String(describing: v)
            headers[key] = value
            raw[key, default: []].append(value)
        }
        var cookies: [String: String] = [:]
        if let http, let fields = http.allHeaderFields as? [String: String] {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: http.url ?? url) { cookies[cookie.name] = cookie.value }
        }
        let status = http?.statusCode ?? 200
        return [
            "status": status,
            "statusText": "\(status) \(HTTPURLResponse.localizedString(forStatusCode: status).capitalized)",
            "headers": headers, "rawHeaders": raw, "cookies": cookies,
            "body": data.base64EncodedString(),
            "url": http?.url?.absoluteString ?? url.absoluteString,
            "redirected": (http?.url ?? url) != url,
            "contentLength": Int(http?.expectedContentLength ?? Int64(data.count)),
        ]
    }

    /// Go's `CanonicalMIMEHeaderKey`, which Seanime's answers use: "content-type" → "Content-Type".
    nonisolated static func canonicalHeaderKey(_ key: String) -> String {
        key.split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
            .joined(separator: "-")
    }

}

/// Seanime's `redirect` option: follow, manual (the redirect itself is the answer) or error.
nonisolated final class SeanimeRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let mode: String
    private let lock = NSLock()
    private var _refused = false
    private var _target: String?

    init(mode: String) { self.mode = mode }

    var refused: Bool { lock.withLock { _refused } }
    var target: String? { lock.withLock { _target } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        switch mode {
        case "manual":
            completionHandler(nil)
        case "error":
            lock.withLock {
                _refused = true
                _target = request.url?.absoluteString
            }
            completionHandler(nil)
        default:
            completionHandler(request)
        }
    }
}
