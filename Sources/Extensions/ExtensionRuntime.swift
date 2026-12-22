//
//  ExtensionRuntime.swift
//  BocchiPlayer
//
//  Runs torrent-source extensions: ES modules written for Shiru, which runs each in a Web Worker.
//  Here they run in one hidden WKWebView, a full browser environment (modules, URL, TextDecoder,
//  AbortController…), with two native bridges:
//
//  - `fetch` goes through URLSession, so sites need no CORS headers (Shiru's Electron side does the same).
//  - `anitomyscript` is the native Anitomy package.
//
//  Module code is served through the `bocchiext:` scheme: `bocchiext://esm.sh/gh/…` is
//  `https://esm.sh/gh/…`, and `bocchiext://local/<path>` a file. Imports inside a module resolve
//  through the same scheme. Every module fetched is kept on disk, so sources load offline too.
//

import Foundation
import WebKit
import CryptoKit
import os
import KitaCore
import Anitomy

@MainActor
final class ExtensionRuntime: NSObject {
    static let shared = ExtensionRuntime()

    static let scheme = "bocchiext"
    private static let pageURL = URL(string: "\(scheme)://bocchi.host/")!

    private var webView: WKWebView?
    private var pageReady: Task<Void, Error>?
    private var loaded: [String: Task<Void, Error>] = [:]
    private let schemeHandler = ModuleSchemeHandler()

    // MARK: - Loading

    /// The hidden page every extension runs in, made the first time it is asked for. Seanime
    /// providers (`SeanimeRuntime`) share it.
    func page() async throws -> WKWebView {
        if let pageReady, let webView {
            try await pageReady.value
            return webView
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: Self.scheme)
        let controller = WKUserContentController()
        controller.addScriptMessageHandler(BridgeHandler(), contentWorld: .page, name: "bocchiFetch")
        controller.addScriptMessageHandler(BridgeHandler(), contentWorld: .page, name: "bocchiAnitomy")
        SeanimeBridgeHandler.install(on: controller)
        controller.addUserScript(WKUserScript(source: Self.prelude, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController = controller
        // The page is in no window; its timers (a provider's waits and retries) must still run.
        configuration.preferences.inactiveSchedulingPolicy = .none
        let view = WKWebView(frame: .zero, configuration: configuration)
        // Answers Seanime's synchronous `$habari.parse` (through `prompt()`); held by the singleton.
        view.uiDelegate = SeanimeHabari.shared
        webView = view
        let ready = Task { @MainActor in
            let delegate = NavigationWaiter()
            view.navigationDelegate = delegate
            view.loadHTMLString("<!doctype html><html><head><meta charset=utf-8></head><body></body></html>", baseURL: Self.pageURL)
            try await delegate.wait()
            // From here on only for `webViewWebContentProcessDidTerminate`.
            view.navigationDelegate = self
        }
        pageReady = ready
        do {
            try await ready.value
        } catch {
            // Not kept: the next source to load makes a new page instead of failing the same way.
            if pageReady == ready {
                pageReady = nil
                webView = nil
            }
            throw error
        }
        return view
    }

    /// Loads (once) and validates a source.
    func ensureLoaded(_ source: InstalledSource) async throws {
        if let task = loaded[source.id] {
            try await task.value
            return
        }
        let task = Task { @MainActor in
            Log.playback.notice("Loading source \(source.config.name, privacy: .public)")
            let view = try await self.page()
            Log.playback.notice("Extension page ready")
            self.schemeHandler.allowLocal(ExtensionStore.localFolders(of: source))
            var lastError: Error = ExtensionError.failedToLoad("The source has no code address.")
            for code in source.codeURLs {
                guard let moduleURL = Self.moduleURL(for: code) else { continue }
                do {
                    let settings = String(data: try JSONEncoder().encode(source.effectiveSettings), encoding: .utf8) ?? "{}"
                    let result = try await view.callAsyncJavaScript(Self.loadScript, arguments: [
                        "id": source.id, "url": moduleURL.absoluteString, "settings": settings,
                    ], in: nil, contentWorld: .page)
                    if let message = result as? String, !message.isEmpty {
                        throw ExtensionError.failedToLoad(message)
                    }
                    return
                } catch {
                    lastError = error
                }
            }
            throw lastError
        }
        loaded[source.id] = task
        do {
            try await task.value
            ExtensionStore.shared.problems[source.id] = nil
        } catch {
            loaded[source.id] = nil
            ExtensionStore.shared.problems[source.id] = Self.describe(error)
            throw error
        }
    }

    /// Loads the enabled sources a few seconds after launch, as Shiru does, so the first search
    /// doesn't wait for the page, the modules and each source's reachability check (about a second).
    /// A source that fails here is tried again by the search. For Seanime's providers only the page is made.
    func warmUp(after delay: Duration = .seconds(3)) {
        Task {
            try? await Task.sleep(for: delay)
            for source in ExtensionStore.shared.enabledSources {
                Task { try? await self.ensureLoaded(source) }
            }
            // Seanime's providers run on the same page. Started by a search instead, WebKit would come up while
            // a video plays: with Xcode's debugger attached, that stops the sound for a moment.
            if StreamProviderStore.shared.providers.contains(where: \.enabled) { _ = try? await SeanimeRuntime.shared.page() }
        }
    }

    func unload(_ id: String) {
        loaded[id] = nil
        Task { _ = try? await webView?.callAsyncJavaScript("delete window.__sources[id]", arguments: ["id": id], in: nil, contentWorld: .page) }
    }

    func updateSettings(_ source: InstalledSource) {
        guard loaded[source.id] != nil, let webView else { return }
        let settings = String(data: (try? JSONEncoder().encode(source.effectiveSettings)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        Task {
            _ = try? await webView.callAsyncJavaScript(
                "const s = window.__sources[id]; if (s) { s.settings = JSON.parse(settings); window.__cache.clear() }",
                arguments: ["id": source.id, "settings": settings], in: nil, contentWorld: .page)
        }
    }

    // MARK: - Querying

    enum QueryKind: String { case single, batch, movie }

    /// What one source finds. Answers are kept for 90 seconds, as Shiru does.
    func query(_ source: InstalledSource, kind: QueryKind, _ query: TorrentQuery, timeout: Duration = TorrentSourceTimeout.search) async throws -> [TorrentResult] {
        try await ensureLoaded(source)
        Log.playback.notice("Asking \(source.config.name, privacy: .public) (\(kind.rawValue, privacy: .public))")
        guard let view = webView else { return [] }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = String(data: try encoder.encode(query), encoding: .utf8) ?? "{}"
        let id = source.id
        // The script, the timeout and the caller's cancellation race; the first ends the wait. A
        // cancelled task doesn't stop `callAsyncJavaScript`, so waiting on it would wait for as long
        // as the source takes, and the search with it. A late answer is dropped.
        let gate = FirstOutcome<String?>()
        let timer = Task {
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            gate.finish(.failure(ExtensionError.timedOut))
        }
        defer { timer.cancel() }
        Task { @MainActor in
            do {
                let answer = try await view.callAsyncJavaScript(Self.queryScript, arguments: ["id": id, "kind": kind.rawValue, "query": json],
                                                                in: nil, contentWorld: .page)
                gate.finish(.success(answer as? String))
            } catch {
                gate.finish(.failure(error))
            }
        }
        let text = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { gate.wait($0) }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
        guard let text, let data = text.data(using: .utf8) else { return [] }
        var results = try await Self.decodeResults(data)
        for i in results.indices {
            results[i].sourceId = source.id
            if results[i].type == nil, kind == .batch { results[i].type = "batch" }
        }
        return results.filter { !$0.hash.isEmpty || !$0.link.isEmpty }
    }

    /// A source can answer with hundreds of torrents; decoded off the main thread.
    @concurrent nonisolated private static func decodeResults(_ data: Data) async throws -> [TorrentResult] {
        try JSONDecoder().decode([TorrentResult].self, from: data)
    }

    static func describe(_ error: Error) -> String {
        if let wk = error as NSError?, wk.domain == WKError.errorDomain,
           let message = wk.userInfo["WKJavaScriptExceptionMessage"] as? String {
            return message
        }
        return error.localizedDescription
    }

    /// The `bocchiext:` address of a module.
    static func moduleURL(for code: String) -> URL? {
        guard let url = URL(string: code) else { return nil }
        if url.isFileURL { return URL(string: "\(scheme)://local\(url.path)") }
        guard let host = url.host else { return nil }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host
        parts.percentEncodedPath = url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true)
        parts.percentEncodedQuery = url.query(percentEncoded: true)
        return parts.url
    }

    // MARK: - Scripts

    private static let loadScript = """
    try {
      const module = await import(url);
      const source = module.default ?? module;
      source.anitomyscript = window.__anitomy;
      source.settings = JSON.parse(settings);
      const valid = typeof source.validate === 'function' ? await source.validate() : true;
      if (!valid) return 'The source appears to be unreachable.';
      window.__sources[id] = source;
      return '';
    } catch (e) {
      return String(e && e.message ? e.message : e);
    }
    """

    private static let queryScript = """
    const source = window.__sources[id];
    if (!source) throw new Error('The source is not loaded.');
    const key = id + '|' + kind + '|' + query;
    const kept = window.__cache.get(key);
    if (kept && Date.now() - kept.at < 90000) return kept.json;
    if (typeof source[kind] !== 'function') return '[]';
    const results = await source[kind](JSON.parse(query));
    const json = JSON.stringify(Array.isArray(results) ? results : []);
    window.__cache.set(key, { at: Date.now(), json });
    return json;
    """

    /// Installed before any extension runs: the native `fetch` and `anitomyscript`.
    private static let prelude = """
    window.__sources = {};
    window.__cache = new Map();
    const __toBase64 = (bytes) => { let s = ''; for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000)); return btoa(s); };
    const __fromBase64 = (b64) => { const s = atob(b64 || ''); const out = new Uint8Array(s.length); for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i); return out; };
    window.fetch = async (input, init = {}) => {
      const request = input instanceof Request ? input : null;
      const url = request ? request.url : String(input instanceof URL ? input.href : input);
      const method = String(init.method || (request && request.method) || 'GET').toUpperCase();
      const headers = {};
      new Headers(init.headers || (request && request.headers) || {}).forEach((v, k) => { headers[k] = v; });
      let body = null;
      const raw = init.body ?? null;
      if (raw != null) {
        if (typeof raw === 'string') body = __toBase64(new TextEncoder().encode(raw));
        else if (raw instanceof URLSearchParams) { body = __toBase64(new TextEncoder().encode(raw.toString())); headers['content-type'] = headers['content-type'] || 'application/x-www-form-urlencoded;charset=UTF-8'; }
        else body = __toBase64(new Uint8Array(await new Response(raw).arrayBuffer()));
      }
      const signal = init.signal || (request && request.signal);
      if (signal && signal.aborted) throw new DOMException('The operation was aborted.', 'AbortError');
      const pending = window.webkit.messageHandlers.bocchiFetch.postMessage({ url, method, headers, body });
      const answer = signal ? await Promise.race([pending, new Promise((_, reject) => signal.addEventListener('abort', () => reject(new DOMException('The operation was aborted.', 'AbortError')), { once: true }))]) : await pending;
      if (answer.error) throw new TypeError(answer.error);
      const status = Math.min(Math.max(answer.status || 200, 200), 599);
      const empty = status === 204 || status === 205 || status === 304 || method === 'HEAD';
      const response = new Response(empty ? null : __fromBase64(answer.body), { status, statusText: answer.statusText || '', headers: answer.headers || {} });
      Object.defineProperty(response, 'url', { value: answer.url || url });
      Object.defineProperty(response, 'redirected', { value: !!answer.redirected });
      return response;
    };
    window.__anitomy = async (input) => {
      const list = Array.isArray(input) ? input : [input];
      const parsed = await window.webkit.messageHandlers.bocchiAnitomy.postMessage(list.map(String));
      return Array.isArray(input) ? parsed : parsed[0];
    };
    """
}

extension ExtensionRuntime: WKNavigationDelegate {
    /// macOS can end the page's process (a source used too much memory). What was loaded died with it;
    /// the next search makes a new page.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        Log.playback.error("The extension page's process ended; the next search starts a new one")
        self.webView = nil
        pageReady = nil
        loaded = [:]
        SeanimeRuntime.shared.pageClosed(webView)
    }
}

/// The two native bridges.
private final class BridgeHandler: NSObject, WKScriptMessageHandlerWithReply {
    @MainActor
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        switch message.name {
        case "bocchiFetch":
            guard let body = message.body as? [String: Any] else { return (["error": "Bad request"], nil) }
            return (await Self.fetch(body), nil)
        case "bocchiAnitomy":
            let names = (message.body as? [String]) ?? []
            return (names.map { Anitomy.parse($0).anitomyscriptObject }, nil)
        default:
            return (nil, "Unknown bridge")
        }
    }

    /// Does an extension's fetch with URLSession. Bodies travel as base64.
    nonisolated static func fetch(_ body: [String: Any]) async -> [String: Any] {
        guard let string = body["url"] as? String, let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return ["error": "Only http and https can be fetched."]
        }
        var request = URLRequest(url: url, timeoutInterval: TorrentSourceTimeout.request)
        request.httpMethod = body["method"] as? String ?? "GET"
        for (key, value) in body["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: key) }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                             forHTTPHeaderField: "User-Agent")
        }
        if let b64 = body["body"] as? String { request.httpBody = Data(base64Encoded: b64) }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] { headers[String(describing: k)] = String(describing: v) }
            return ["status": http?.statusCode ?? 200, "statusText": HTTPURLResponse.localizedString(forStatusCode: http?.statusCode ?? 200),
                    "headers": headers, "body": data.base64EncodedString(), "url": response.url?.absoluteString ?? string,
                    "redirected": response.url != url]
        } catch {
            return ["error": error.localizedDescription]
        }
    }
}

/// Serves `bocchiext:` module requests from the network (or a file), keeping a copy on disk.
private final class ModuleSchemeHandler: NSObject, WKURLSchemeHandler {
    private let cache: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
        .appendingPathComponent("ExtensionModules", isDirectory: true)
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Where `bocchiext://local/…` may read: the folders of the sources loaded from disk.
    private var localFolders: [URL] = []

    func allowLocal(_ folders: [URL]) {
        for folder in folders where !localFolders.contains(folder) { localFolders.append(folder) }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let id = ObjectIdentifier(task)
        running[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            let (data, type) = await self.load(url)
            defer { self.running[id] = nil }
            guard !Task.isCancelled else { return }
            if let data {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                    "Content-Type": type, "Access-Control-Allow-Origin": "*", "Cache-Control": "no-store",
                ])!
                task.didReceive(response)
                task.didReceive(data)
                task.didFinish()
            } else {
                task.didFailWithError(URLError(.resourceUnavailable))
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    private func load(_ url: URL) async -> (Data?, String) {
        let type = "text/javascript; charset=utf-8"
        if url.host == "bocchi.host" { return (Data("<!doctype html><html></html>".utf8), "text/html") }
        if url.host == "local" {
            var path = url.path
            if (path as NSString).pathExtension.isEmpty { path += ".js" }
            // Only the folders of sources added from disk: any module on the page can ask for this
            // scheme, and the answer is readable from every origin (module imports need that).
            let file = URL(fileURLWithPath: path)
            guard ExtensionStore.isInside(file, folders: localFolders) else {
                Log.network.error("Extension module outside the local sources' folders: \(file.path, privacy: .public)")
                return (nil, type)
            }
            return (try? Data(contentsOf: file), type)
        }
        guard let host = url.host else { return (nil, type) }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.percentEncodedPath = url.path(percentEncoded: true)
        parts.percentEncodedQuery = url.query(percentEncoded: true)
        guard let remote = parts.url else { return (nil, type) }
        let key = cache?.appendingPathComponent(SHA256.hash(data: Data(remote.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined() + ".js")
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: remote, timeoutInterval: 20))
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                if let key, let cache {
                    try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
                    try? data.write(to: key, options: .atomic)
                }
                return (data, type)
            }
        } catch {
            Log.network.error("Extension module \(remote.absoluteString, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        // Offline (or the host is down): what was kept.
        return (key.flatMap { try? Data(contentsOf: $0) }, type)
    }
}

/// The first of several outcomes, for one waiter; the rest are dropped. The outcome may come before
/// the waiter does.
nonisolated final class FirstOutcome<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, Error>?
        var outcome: Result<T, Error>?
        var done = false
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    func wait(_ continuation: CheckedContinuation<T, Error>) {
        let ready: Result<T, Error>? = state.withLock { s in
            if let outcome = s.outcome {
                s.outcome = nil
                return outcome
            }
            s.continuation = continuation
            return nil
        }
        if let ready { continuation.resume(with: ready) }
    }

    func finish(_ outcome: Result<T, Error>) {
        let waiting: CheckedContinuation<T, Error>? = state.withLock { s in
            guard !s.done else { return nil }
            s.done = true
            guard let c = s.continuation else {
                s.outcome = outcome
                return nil
            }
            s.continuation = nil
            return c
        }
        waiting?.resume(with: outcome)
    }
}

@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var result: Result<Void, Error>?

    func wait() async throws {
        if let result { return try result.get() }
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    private func finish(_ r: Result<Void, Error>) {
        guard result == nil else { return }
        result = r
        continuation?.resume(with: r)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(WKError(.webContentProcessTerminated))) }
}
