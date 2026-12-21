// seanime-chromedp-probe.js — BocchiPlayer
//
// Injected at document start into every frame of a ChromeDP browser (a hidden WKWebView). Reports
// the requests the page makes — fetch, XHR, media and <source> addresses, and anything resource
// timing sees — so the host can hand providers Chrome-DevTools-shaped `Network.*` events. WebKit has
// no DevTools protocol for apps; this is the stand-in.

(function () {
  'use strict';
  if (window.__bocchiProbe) return;
  window.__bocchiProbe = true;
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.bocchiProbe;
  if (!handler) return;

  const seen = new Set();
  let counter = 0;
  const nextId = () => 'p' + Date.now().toString(36) + '.' + (++counter);
  const absolute = (u) => { try { return new URL(String(u), document.baseURI).href; } catch (_) { return String(u); } };
  function send(msg) {
    try { handler.postMessage(msg); } catch (_) { /* the page is going away */ }
  }
  function request(url, method, type, headers, postData) {
    url = absolute(url);
    if (!/^https?:/i.test(url)) return null;
    const requestId = nextId();
    seen.add(url);
    const msg = { phase: 'request', url, method: method || 'GET', type, requestId, headers: headers || {} };
    if (typeof postData === 'string') msg.postData = postData.slice(0, 65536);
    send(msg);
    return requestId;
  }
  function response(requestId, url, status, type, mimeType, headers) {
    if (!requestId) return;
    send({ phase: 'response', requestId, url: absolute(url), status, type, mimeType: mimeType || '', headers: headers || {} });
  }
  const headerMap = (h) => {
    const out = {};
    try {
      if (!h) return out;
      if (typeof Headers !== 'undefined' && h instanceof Headers) h.forEach((v, k) => { out[k] = v; });
      else if (Array.isArray(h)) h.forEach(([k, v]) => { out[k] = String(v); });
      else for (const k of Object.keys(h)) out[k] = String(h[k]);
    } catch (_) {}
    return out;
  };

  // fetch
  const realFetch = window.fetch;
  if (realFetch) {
    window.fetch = function (input, init) {
      let url, method = 'GET', headers = {}, body;
      try {
        if (input && typeof input === 'object' && 'url' in input) { url = input.url; method = input.method || method; headers = headerMap(input.headers); }
        else url = input;
        if (init) { method = init.method || method; headers = Object.assign(headers, headerMap(init.headers)); body = init.body; }
      } catch (_) {}
      const id = request(url, String(method).toUpperCase(), 'Fetch', headers, typeof body === 'string' ? body : undefined);
      const p = realFetch.apply(this, arguments);
      p.then((r) => response(id, r.url || url, r.status, 'Fetch', r.headers.get('content-type'), headerMap(r.headers)), () => {});
      return p;
    };
  }

  // XMLHttpRequest
  const XHR = window.XMLHttpRequest && window.XMLHttpRequest.prototype;
  if (XHR) {
    const open = XHR.open, sendX = XHR.send, setHeader = XHR.setRequestHeader;
    XHR.open = function (method, url) {
      this.__bocchi = { method: String(method || 'GET').toUpperCase(), url, headers: {} };
      return open.apply(this, arguments);
    };
    XHR.setRequestHeader = function (k, v) {
      if (this.__bocchi) this.__bocchi.headers[k] = String(v);
      return setHeader.apply(this, arguments);
    };
    XHR.send = function (body) {
      const info = this.__bocchi;
      if (info) {
        const id = request(info.url, info.method, 'XHR', info.headers, typeof body === 'string' ? body : undefined);
        this.addEventListener('loadend', () => {
          response(id, this.responseURL || info.url, this.status, 'XHR', this.getResponseHeader('content-type'), {});
        });
      }
      return sendX.apply(this, arguments);
    };
  }

  // Media addresses: <video src>, <source src>, and setAttribute('src', …) on them.
  function hookSrc(proto, type) {
    if (!proto) return;
    const desc = Object.getOwnPropertyDescriptor(proto, 'src');
    if (!desc || !desc.set) return;
    Object.defineProperty(proto, 'src', {
      configurable: true,
      enumerable: desc.enumerable,
      get: desc.get,
      set(v) { request(v, 'GET', type); return desc.set.call(this, v); },
    });
  }
  hookSrc(window.HTMLMediaElement && HTMLMediaElement.prototype, 'Media');
  hookSrc(window.HTMLSourceElement && HTMLSourceElement.prototype, 'Media');
  const setAttribute = Element.prototype.setAttribute;
  Element.prototype.setAttribute = function (name, value) {
    try {
      if (String(name).toLowerCase() === 'src' && (this instanceof HTMLMediaElement || this instanceof HTMLSourceElement)) request(value, 'GET', 'Media');
    } catch (_) {}
    return setAttribute.apply(this, arguments);
  };

  // Media players often build their own requests; resource timing still sees them.
  const kind = (t) => ({ xmlhttprequest: 'XHR', fetch: 'Fetch', script: 'Script', img: 'Image', css: 'Stylesheet', link: 'Stylesheet',
    iframe: 'Document', video: 'Media', audio: 'Media', track: 'TextTrack' })[t] || 'Other';
  function sweep(list) {
    for (const e of list) {
      if (seen.has(e.name)) continue;
      const id = request(e.name, 'GET', kind(e.initiatorType));
      if (id && e.responseStatus) response(id, e.name, e.responseStatus, kind(e.initiatorType), '', {});
    }
  }
  try {
    new PerformanceObserver((l) => sweep(l.getEntries())).observe({ type: 'resource', buffered: true });
  } catch (_) {
    setInterval(() => sweep(performance.getEntriesByType('resource')), 500);
  }

  // Autoplaying pages stay silent.
  document.addEventListener('play', (e) => { try { e.target.muted = true; } catch (_) {} }, true);
})();
