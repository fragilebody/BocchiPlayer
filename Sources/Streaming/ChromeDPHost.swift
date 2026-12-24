//
//  ChromeDPHost.swift
//  BocchiPlayer
//
//  Seanime's `ChromeDP` (seanime/internal/goja/goja_bindings/chromedp.go) drives a real Chrome. Here
//  each "browser" is a hidden WKWebView instead: WebKit is on every Mac, and a normal page that says
//  it is Safari is what Cloudflare expects to see, where headless Chrome is often turned away.
//
//  - The views are in no window. `inactiveSchedulingPolicy = .none` keeps their timers running.
//  - One provider's browsers share an in-memory website data store for the app's run, so a site's
//    cookies (a Cloudflare clearance among them) carry over from one call to the next.
//  - `listenTarget` gets Chrome-DevTools-shaped network events built from what
//    `seanime-chromedp-probe.js` sees in each frame (fetch, XHR, media `src`, resource timing).
//

import Foundation
import WebKit
import os
import KitaCore

nonisolated enum ChromeDPError: LocalizedError {
    case unknownBrowser
    case timedOut(String)
    case noElement(String)
    case unsupported(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unknownBrowser: return "the browser is closed"
        case .timedOut(let what): return "context deadline exceeded (\(what))"
        case .noElement(let selector): return "no element matches \(selector)"
        case .unsupported(let method): return "\(method) is not supported in BocchiPlayer"
        case .failed(let why): return why
        }
    }
}

@MainActor
final class ChromeDPHost {
    static let shared = ChromeDPHost()

    static let defaultTimeout: Double = 30
    /// The longest timeout or wait a provider can ask for (seconds).
    static let longestWait: Double = 120
    static let maxBrowsers = 2
    /// A browser nobody closes is closed after this long.
    static let maxLifetime: Duration = .seconds(300)

    /// The extension page, where `listenTarget` callbacks live.
    weak var eventPage: WKWebView?

    private var browsers: [String: ChromeDPBrowser] = [:]
    private var stores: [String: WKWebsiteDataStore] = [:]
    private var open = 0
    /// Calls waiting for one of the `maxBrowsers` places, oldest first.
    private struct Waiter {
        let id: Int
        let ext: String
        let continuation: CheckedContinuation<Void, Error>
    }
    private var waiting: [Waiter] = []
    private var counter = 0

    var openBrowserCount: Int { browsers.count }

    /// One message from the page: `op`, `ext`, and the op's arguments.
    func handle(_ body: [String: Any]) async -> [String: Any] {
        let op = body["op"] as? String ?? ""
        let ext = body["ext"] as? String ?? ""
        do {
            let value = try await perform(op, ext: ext, body)
            return ["value": value ?? NSNull()]
        } catch {
            return ["error": ExtensionRuntime.describe(error)]
        }
    }

    /// Closes every browser a provider opened, and refuses those it waits for (its calls ended, or it
    /// was unloaded or removed).
    func closeAll(of ext: String) {
        let refused = waiting.filter { $0.ext == ext }
        waiting.removeAll { $0.ext == ext }
        for waiter in refused { waiter.continuation.resume(throwing: ChromeDPError.unknownBrowser) }
        for browser in browsers.values where browser.ext == ext { close(browser) }
    }

    // MARK: - Operations

    private func perform(_ op: String, ext: String, _ body: [String: Any]) async throws -> Any? {
        let options = body["options"] as? [String: Any] ?? [:]
        switch op {
        case "newBrowser":
            return try await newBrowser(ext: ext, options: options).id
        case "scrape", "screenshotPage", "evaluatePage":
            guard let url = body["url"] as? String else { throw ChromeDPError.failed("a URL is required") }
            let browser = try await newBrowser(ext: ext, options: options)
            defer { close(browser) }
            try await browser.navigate(url)
            if let selector = options["waitSelector"] as? String, !selector.isEmpty { try await browser.wait(selector, visible: true) }
            if let ms = options["waitDuration"] as? Double, ms > 0 { try? await Task.sleep(for: .milliseconds(Int(min(ms, Self.longestWait * 1000)))) }
            switch op {
            case "scrape": return try await browser.evaluate("document.documentElement.outerHTML")
            case "screenshotPage": return try await browser.screenshot(selector: nil)
            default: return try await browser.evaluate(body["script"] as? String ?? "")
            }
        default:
            break
        }
        guard let id = body["browser"] as? String, let browser = browsers[id] else { throw ChromeDPError.unknownBrowser }
        let selector = body["selector"] as? String ?? ""
        switch op {
        case "navigate": try await browser.navigate(body["url"] as? String ?? ""); return nil
        case "waitVisible": try await browser.wait(selector, visible: true); return nil
        case "waitReady": try await browser.wait(selector, visible: false); return nil
        case "click":
            try await browser.wait(selector, visible: true)
            _ = try await browser.run("const e = document.querySelector(s); e.scrollIntoView({block: 'center'}); e.click(); return null",
                                      ["s": selector])
            return nil
        case "sendKeys":
            try await browser.wait(selector, visible: true)
            _ = try await browser.run("""
                const e = document.querySelector(s); e.focus();
                if ('value' in e) { e.value = (e.value || '') + t; } else { e.textContent = (e.textContent || '') + t; }
                e.dispatchEvent(new Event('input', {bubbles: true})); e.dispatchEvent(new Event('change', {bubbles: true}));
                return null
                """, ["s": selector, "t": body["text"] as? String ?? ""])
            return nil
        case "evaluate": return try await browser.evaluate(body["script"] as? String ?? "")
        case "innerHTML", "outerHTML", "text", "attribute":
            try await browser.wait(selector, visible: false)
            let read: String
            switch op {
            case "innerHTML": read = "e.innerHTML"
            case "outerHTML": read = "e.outerHTML"
            case "text": read = "e.innerText"
            default: read = "e.getAttribute(n)"
            }
            return try await browser.run("const e = document.querySelector(s); return \(read)", ["s": selector, "n": body["name"] as? String ?? ""])
        case "screenshot": return try await browser.screenshot(selector: selector.isEmpty ? nil : selector)
        case "fullScreenshot": return try await browser.screenshot(selector: nil)
        case "listen": browser.listens = true; return nil
        case "close": close(browser); return nil
        case "executeCDP": return try await executeCDP(browser, method: body["method"] as? String ?? "", params: body["params"] as? [String: Any] ?? [:])
        default: throw ChromeDPError.unsupported(op)
        }
    }

    /// The DevTools commands a provider can send. The rest are refused by name.
    private func executeCDP(_ browser: ChromeDPBrowser, method: String, params: [String: Any]) async throws -> Any? {
        switch method {
        case "Network.enable", "Page.enable", "Runtime.enable", "DOM.enable", "Log.enable",
             "Network.disable", "Page.disable", "Runtime.disable":
            return [String: Any]()
        case "Page.navigate":
            try await browser.navigate(params["url"] as? String ?? "")
            return ["frameId": browser.id]
        case "Page.reload":
            browser.webView.reload()
            return [String: Any]()
        case "Runtime.evaluate":
            let value = try await browser.evaluateExpression(params["expression"] as? String ?? "")
            return ["result": ["type": Self.jsType(value), "value": value ?? NSNull()]]
        case "Network.getCookies", "Storage.getCookies", "Network.getAllCookies":
            let cookies = await browser.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            let host = browser.webView.url?.host
            let urls = (params["urls"] as? [String])?.compactMap { URL(string: $0)?.host }
            let picked = cookies.filter { cookie in
                guard method == "Network.getCookies" else { return true }
                let hosts = urls ?? [host].compactMap { $0 }
                return hosts.isEmpty || hosts.contains { $0.hasSuffix(cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
            }
            return ["cookies": picked.map { c -> [String: Any] in
                ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path, "secure": c.isSecure,
                 "httpOnly": c.isHTTPOnly, "expires": c.expiresDate?.timeIntervalSince1970 ?? -1, "session": c.isSessionOnly]
            }]
        default:
            throw ChromeDPError.unsupported(method)
        }
    }

    nonisolated static func jsType(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return "undefined"
        case is String: return "string"
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? "boolean" : "number"
        default: return "object"
        }
    }

    // MARK: - Browsers

    private func newBrowser(ext: String, options: [String: Any]) async throws -> ChromeDPBrowser {
        let timeout = min((options["timeout"] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? Self.defaultTimeout, Self.longestWait)
        // Code left running after its call ended (a timeout) gets no more browsers: nothing would close them.
        guard SeanimeRuntime.shared.isAnswering(ext) else { throw ChromeDPError.failed("the call has ended") }
        try await acquire(for: ext, timeout: timeout)
        guard SeanimeRuntime.shared.isAnswering(ext) else {
            release()
            throw ChromeDPError.failed("the call has ended")
        }
        counter += 1
        let store = stores[ext] ?? .nonPersistent()
        stores[ext] = store
        let browser = ChromeDPBrowser(id: "browser-\(counter)", ext: ext, timeout: timeout, store: store,
                                      userAgent: (options["userAgent"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? SeanimeFetch.safariUserAgent)
        browser.onEvent = { [weak self] browser, kind, event in self?.deliver(browser, kind: kind, event: event) }
        browsers[browser.id] = browser
        Log.playback.notice("[\(ext, privacy: .public)] ChromeDP: opened \(browser.id, privacy: .public)")
        let id = browser.id
        browser.lifetime = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.maxLifetime)) != nil, let self, let browser = self.browsers[id] else { return }
            Log.playback.notice("[\(ext, privacy: .public)] ChromeDP: \(id, privacy: .public) was never closed; closing it")
            self.close(browser)
        }
        return browser
    }

    private func close(_ browser: ChromeDPBrowser) {
        guard browsers.removeValue(forKey: browser.id) != nil else { return }
        browser.tearDown()
        Log.playback.notice("[\(browser.ext, privacy: .public)] ChromeDP: closed \(browser.id, privacy: .public)")
        release()
    }

    /// Takes one of the places, waiting at most `timeout` seconds for it.
    private func acquire(for ext: String, timeout: Double) async throws {
        if open < Self.maxBrowsers {
            open += 1
            return
        }
        counter += 1
        let id = counter
        let timer = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(timeout))) != nil, let self,
                  let index = self.waiting.firstIndex(where: { $0.id == id }) else { return }
            self.waiting.remove(at: index).continuation.resume(throwing: ChromeDPError.timedOut("waiting for a free browser"))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { waiting.append(Waiter(id: id, ext: ext, continuation: $0)) }
    }

    private func release() {
        if waiting.isEmpty {
            open = max(0, open - 1)
        } else {
            waiting.removeFirst().continuation.resume()
        }
    }

    /// A network event for the provider's `listenTarget` callbacks.
    private func deliver(_ browser: ChromeDPBrowser, kind: String, event: [String: Any]) {
        guard browser.listens, let page = eventPage else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: event), let json = String(data: data, encoding: .utf8) else { return }
        Task {
            _ = try? await page.callAsyncJavaScript("window.__seanime && window.__seanime.chromeEvent(b, k, JSON.parse(e)); return null",
                                                    arguments: ["b": browser.id, "k": kind, "e": json], in: nil, contentWorld: .page)
        }
    }

    /// What `seanime-chromedp-probe.js` reports, once per page script load.
    static let probeSource: String = {
        guard let url = Bundle.main.url(forResource: "seanime-chromedp-probe", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return source
    }()
}

/// One hidden page.
@MainActor
final class ChromeDPBrowser: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let id: String
    let ext: String
    let timeout: Double
    let webView: WKWebView
    var listens = false
    var lifetime: Task<Void, Never>?
    var onEvent: ((ChromeDPBrowser, String, [String: Any]) -> Void)?

    private var pendingNavigation: CheckedContinuation<Void, Error>?
    private var requestCounter = 0
    private var isClosed = false
    private let started = Date()

    init(id: String, ext: String, timeout: Double, store: WKWebsiteDataStore, userAgent: String) {
        self.id = id
        self.ext = ext
        self.timeout = timeout
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let controller = WKUserContentController()
        if !ChromeDPHost.probeSource.isEmpty {
            controller.addUserScript(WKUserScript(source: ChromeDPHost.probeSource, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        configuration.userContentController = controller
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        super.init()
        controller.add(WeakMessageHandler(self), name: "bocchiProbe")
        webView.navigationDelegate = self
        // A plain web view's own agent names no browser, and `fetch` must send the same one: a
        // Cloudflare clearance is tied to it.
        webView.customUserAgent = userAgent
    }

    func tearDown() {
        isClosed = true
        lifetime?.cancel()
        pendingNavigation?.resume(throwing: ChromeDPError.unknownBrowser)
        pendingNavigation = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.loadHTMLString("", baseURL: nil)
    }

    // MARK: Calls

    func navigate(_ address: String) async throws {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw ChromeDPError.failed("cannot navigate to \(address)")
        }
        pendingNavigation?.resume(throwing: ChromeDPError.failed("navigation replaced"))
        pendingNavigation = nil
        try await withTimeout("navigate \(address)") {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.pendingNavigation = continuation
                self.webView.load(URLRequest(url: url))
            }
        }
    }

    /// Waits for `selector` to be in the page (and shown, with `visible`).
    func wait(_ selector: String, visible: Bool) async throws {
        let check = visible
            ? "const e = document.querySelector(s); if (!e) return false; const r = e.getBoundingClientRect(); const st = getComputedStyle(e); return r.width > 0 && r.height > 0 && st.visibility !== 'hidden' && st.display !== 'none'"
            : "return !!document.querySelector(s) && document.readyState !== 'loading'"
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isClosed { throw ChromeDPError.unknownBrowser }
            if let found = try? await run(check, ["s": selector]) as? Bool, found { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ChromeDPError.timedOut("waiting for \(selector)")
    }

    /// Seanime's `evaluate`: code without `return` is wrapped as `(function() { return CODE; })()`;
    /// promises are not awaited.
    func evaluate(_ code: String) async throws -> Any? {
        let wrapped = code.contains("return") ? code : "(function() { return \(code); })()"
        return try await evaluateExpression(wrapped)
    }

    /// Evaluates a script in the page's own world and gives back its JSON value. `evaluateJavaScript`
    /// is not held to the page's Content-Security-Policy.
    func evaluateExpression(_ script: String) async throws -> Any? {
        try await withTimeout("evaluate") {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
                self.webView.evaluateJavaScript(script, in: nil, in: .page) { result in
                    switch result {
                    case .success(let value): continuation.resume(returning: Self.jsonSafe(value))
                    case .failure(let error):
                        let ns = error as NSError
                        // `undefined` (or a function, a promise, a DOM node) is no failure in Chrome either.
                        if ns.domain == WKError.errorDomain, ns.code == WKError.javaScriptResultTypeIsUnsupported.rawValue {
                            continuation.resume(returning: nil)
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    /// Runs a function body with arguments (the host's own helpers).
    func run(_ body: String, _ arguments: [String: Any]) async throws -> Any? {
        let value = try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
        return Self.jsonSafe(value)
    }

    /// A PNG of the element (or the page as shown), base64.
    func screenshot(selector: String?) async throws -> String {
        let configuration = WKSnapshotConfiguration()
        if let selector {
            try await wait(selector, visible: true)
            let rect = try await run("const r = document.querySelector(s).getBoundingClientRect(); return [r.x, r.y, r.width, r.height]",
                                     ["s": selector]) as? [Double] ?? []
            if rect.count == 4 { configuration.rect = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]) }
        }
        let image = try await webView.takeSnapshot(configuration: configuration)
        #if os(macOS)
        let png = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        #else
        let png = image.pngData()
        #endif
        guard let png else { throw ChromeDPError.failed("screenshot failed") }
        return png.base64EncodedString()
    }

    /// The work's outcome, or a timeout after `timeout` seconds, whichever comes first.
    private func withTimeout<T>(_ what: String, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let settled = Flag()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let timer = Task { @MainActor [timeout] in
                guard (try? await Task.sleep(for: .seconds(timeout))) != nil, !settled.value else { return }
                settled.value = true
                continuation.resume(throwing: ChromeDPError.timedOut(what))
            }
            Task { @MainActor in
                do {
                    let value = try await work()
                    guard !settled.value else { return }
                    settled.value = true
                    timer.cancel()
                    continuation.resume(returning: value)
                } catch {
                    guard !settled.value else { return }
                    settled.value = true
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @MainActor private final class Flag { var value = false }

    /// Values WebKit hands back, made safe to send on to the extension page as JSON.
    nonisolated static func jsonSafe(_ value: Any?) -> Any? {
        guard let value else { return nil }
        if value is NSNull { return nil }
        if JSONSerialization.isValidJSONObject([value]) { return value }
        if let date = value as? Date { return date.timeIntervalSince1970 * 1000 }
        return String(describing: value)
    }

    // MARK: Navigation and network events

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pendingNavigation?.resume()
        pendingNavigation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishFailed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishFailed(error)
    }

    private func finishFailed(_ error: Error) {
        // A navigation that replaced this one (a redirect by script) is not a failure of the page.
        if (error as NSError).code == NSURLErrorCancelled { return }
        pendingNavigation?.resume(throwing: error)
        pendingNavigation = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return action.targetFrame == nil ? .cancel : .allow
        }
        // No new windows: a pop-up's address is loaded nowhere.
        guard let frame = action.targetFrame else { return .cancel }
        report(url: url.absoluteString, method: action.request.httpMethod ?? "GET", type: "Document",
               documentURL: frame.isMainFrame ? url.absoluteString : (frame.request.url?.absoluteString ?? ""),
               frameId: frame.isMainFrame ? id : "\(id)-frame")
        if frame.isMainFrame == false {
            onEvent?(self, "target", ["method": "Page.frameNavigated",
                                      "params": ["frame": ["id": "\(id)-frame", "url": url.absoluteString, "parentId": id]]])
        }
        return .allow
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let url = body["url"] as? String else { return }
        let frameURL = message.frameInfo.request.url?.absoluteString ?? ""
        let frameId = message.frameInfo.isMainFrame ? id : "\(id)-frame"
        if (body["phase"] as? String) == "response" {
            requestCounter += 1
            onEvent?(self, "target", [
                "method": "Network.responseReceived",
                "params": ["requestId": body["requestId"] as? String ?? "\(id).\(requestCounter)", "frameId": frameId,
                           "type": body["type"] as? String ?? "Other", "timestamp": Date().timeIntervalSince(started),
                           "response": ["url": url, "status": body["status"] as? Int ?? 0, "mimeType": body["mimeType"] as? String ?? "",
                                        "headers": body["headers"] as? [String: String] ?? [:]]],
            ])
        } else {
            report(url: url, method: body["method"] as? String ?? "GET", type: body["type"] as? String ?? "Other",
                   documentURL: frameURL, frameId: frameId, headers: body["headers"] as? [String: String] ?? [:],
                   requestId: body["requestId"] as? String, postData: body["postData"] as? String)
        }
    }

    private func report(url: String, method: String, type: String, documentURL: String, frameId: String,
                        headers: [String: String] = [:], requestId: String? = nil, postData: String? = nil) {
        requestCounter += 1
        var request: [String: Any] = ["url": url, "method": method, "headers": headers]
        if let postData { request["postData"] = postData; request["hasPostData"] = true }
        let event: [String: Any] = [
            "method": "Network.requestWillBeSent",
            "params": ["requestId": requestId ?? "\(id).\(requestCounter)", "loaderId": id, "documentURL": documentURL,
                       "request": request, "timestamp": Date().timeIntervalSince(started),
                       "wallTime": Date().timeIntervalSince1970, "type": type, "frameId": frameId,
                       "initiator": ["type": "script"]],
        ]
        onEvent?(self, "target", event)
    }
}

/// `WKUserContentController` keeps its handlers strongly; this keeps the browser free to go.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
