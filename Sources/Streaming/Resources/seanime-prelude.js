// seanime-prelude.js — BocchiPlayer
//
// What Seanime's extension runtime (goja, seanime/internal/goja/goja_bindings) gives an online-streaming
// provider, rebuilt for the hidden WebKit page BocchiPlayer runs extensions in. Loaded once into that
// page, after the vendored crypto-js and Sucrase. Each provider gets bindings of its own (its own
// `fetch`, `$store`, `$getUserPreference`, `ChromeDP`…) passed to its code as function parameters.
//
// Where Seanime differs from a browser, this follows Seanime: `fetch` answers a plain object whose
// `text()` and `json()` are synchronous, `CryptoJS` is Seanime's own (key and IV rules included), and
// `LoadDoc` is goquery-style (`each` hands a wrapped selection, `length()` is a function).

(function () {
  'use strict';
  if (window.__seanime) return;

  const RealCryptoJS = window.CryptoJS;
  try { delete window.CryptoJS; } catch (_) { window.CryptoJS = undefined; }
  const sucrase = window.__bocchiSucrase;
  const enc8 = new TextEncoder();
  const dec8 = new TextDecoder();
  const post = (name, body) => window.webkit.messageHandlers[name].postMessage(body);

  // ---------------------------------------------------------------- bytes

  function toB64(bytes) {
    let s = '';
    for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  }
  function fromB64(b64, strict) {
    let s = String(b64 || '').replace(/\s+/g, '');
    if (!strict) {
      s = s.replace(/-/g, '+').replace(/_/g, '/');
      if (s.length % 4) s += '===='.slice(s.length % 4);
    }
    let raw;
    try { raw = atob(s); } catch (e) {
      if (strict) throw new Error('Failed to decode ciphertext: illegal base64 data');
      return new Uint8Array(0);
    }
    const out = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
    return out;
  }
  function isBytesLike(x) {
    return x instanceof ArrayBuffer || ArrayBuffer.isView(x) || Array.isArray(x) || (x && x.__bytes instanceof Uint8Array);
  }
  function bytesOf(x) {
    if (x == null) return new Uint8Array(0);
    if (typeof x === 'string') return enc8.encode(x);
    if (x && x.__bytes instanceof Uint8Array) return x.__bytes;
    if (x instanceof Uint8Array) return x;
    if (x instanceof ArrayBuffer) return new Uint8Array(x);
    if (ArrayBuffer.isView(x)) return new Uint8Array(x.buffer, x.byteOffset, x.byteLength);
    if (Array.isArray(x)) return Uint8Array.from(x);
    return enc8.encode(String(x));
  }
  const hexOf = (b) => Array.from(b, (v) => v.toString(16).padStart(2, '0')).join('');
  function fromHex(s) {
    s = String(s || '');
    if (s.length % 2 || /[^0-9a-f]/i.test(s)) return new Uint8Array(0);
    const out = new Uint8Array(s.length / 2);
    for (let i = 0; i < out.length; i++) out[i] = parseInt(s.substr(i * 2, 2), 16);
    return out;
  }
  const latin1Of = (b) => { let s = ''; for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i]); return s; };
  const fromLatin1 = (s) => { s = String(s || ''); const o = new Uint8Array(s.length); for (let i = 0; i < s.length; i++) o[i] = s.charCodeAt(i) & 0xff; return o; };
  function fromUtf16(s, little) {
    s = String(s || '');
    const o = new Uint8Array(s.length * 2);
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      o[i * 2 + (little ? 1 : 0)] = c >> 8;
      o[i * 2 + (little ? 0 : 1)] = c & 0xff;
    }
    return o;
  }
  function utf16Of(b, little) {
    let s = '';
    for (let i = 0; i + 1 < b.length; i += 2) s += String.fromCharCode(little ? (b[i + 1] << 8) | b[i] : (b[i] << 8) | b[i + 1]);
    return s;
  }
  function describe(e) {
    if (e == null) return 'Unknown error';
    if (typeof e === 'string') return e;
    if (e instanceof Error) return e.message || String(e);
    if (typeof e === 'object' && typeof e.message === 'string') return e.message;
    try { return JSON.stringify(e); } catch (_) { return String(e); }
  }
  function safeJSON(v) {
    try { return JSON.stringify(v); } catch (_) { return String(v); }
  }

  // ---------------------------------------------------------------- console

  function makeConsole(ext) {
    const fmt = (args) => args.map((a) => typeof a === 'string' ? a : a instanceof Error ? (a.stack || a.message) : safeJSON(a)).join(' ');
    const send = (level) => (...args) => {
      try { post('bocchiLog', { ext, level, text: fmt(args).slice(0, 4000) }); } catch (_) {}
    };
    return { log: send('log'), info: send('info'), debug: send('log'), trace: send('log'), warn: send('warn'), error: send('error') };
  }

  // ---------------------------------------------------------------- fetch

  /// Header lookups that ignore case, like Go's http.Header.Get.
  function headerObject(obj) {
    return new Proxy(obj || {}, {
      get(target, key) {
        if (typeof key !== 'string' || key in target) return target[key];
        const low = key.toLowerCase();
        for (const k of Object.keys(target)) if (k.toLowerCase() === low) return target[k];
        return undefined;
      },
    });
  }
  const hasHeader = (h, name) => Object.keys(h).some((k) => k.toLowerCase() === name);

  function makeFetch(ext) {
    return async function fetch(input, opts) {
      opts = opts || {};
      const url = String(input && typeof input === 'object' && 'href' in input ? input.href : input && typeof input === 'object' && 'url' in input ? input.url : input);
      const method = String(opts.method || 'GET').toUpperCase();
      const headers = {};
      if (opts.headers) {
        if (typeof Headers !== 'undefined' && opts.headers instanceof Headers) opts.headers.forEach((v, k) => { headers[k] = v; });
        else for (const k of Object.keys(opts.headers)) { const v = opts.headers[k]; if (v != null) headers[k] = String(v); }
      }
      let body = null;
      const b = opts.body;
      if (b != null) {
        if (typeof b === 'string') body = toB64(enc8.encode(b));
        else if (b instanceof FormData || b instanceof URLSearchParams || b instanceof Blob) {
          const r = new Request('https://bocchi.invalid/', { method: 'POST', body: b });
          const type = r.headers.get('content-type');
          if (type && !hasHeader(headers, 'content-type')) headers['Content-Type'] = type;
          body = toB64(new Uint8Array(await r.arrayBuffer()));
        } else if (isBytesLike(b)) body = toB64(bytesOf(b));
        else if (typeof b === 'object') {
          body = toB64(enc8.encode(JSON.stringify(b)));
          if (!hasHeader(headers, 'content-type')) headers['Content-Type'] = 'application/json';
        } else body = toB64(enc8.encode(String(b)));
      }
      const signal = opts.signal;
      const aborted = () => (signal && signal.reason) || new Error('AbortError: The operation was aborted');
      if (signal && signal.aborted) throw aborted();
      const pending = post('bocchiSeanimeFetch', {
        ext, url, method, headers, body,
        timeout: Number(opts.timeout) > 0 ? Number(opts.timeout) : 35,
        ext,
        redirect: String(opts.redirect || 'follow'),
      });
      const a = signal
        ? await Promise.race([pending, new Promise((_, reject) => signal.addEventListener('abort', () => reject(aborted()), { once: true }))])
        : await pending;
      if (!a || a.error) throw new Error((a && a.error) || 'The request failed');
      const bytes = fromB64(a.body);
      let text = null;
      let list = null;
      let json;
      let parsed = false;
      const textOf = () => (text === null ? (text = dec8.decode(bytes)) : text);
      const h = headerObject(a.headers || {});
      return {
        status: a.status,
        statusText: a.statusText || '',
        method,
        ok: a.status >= 200 && a.status < 300,
        url: a.url || url,
        redirected: !!a.redirected,
        headers: h,
        rawHeaders: a.rawHeaders || {},
        cookies: a.cookies || {},
        contentType: h['Content-Type'] || '',
        contentLength: a.contentLength,
        // Go's bytes are a plain array there: `Array.isArray(body)` is true, and `map` and `concat` give arrays.
        // Few providers read it, so it is only made for those.
        get body() { return list || (list = Array.from(bytes)); },
        text: textOf,
        json: () => {
          if (!parsed) {
            parsed = true;
            try { json = bytes.length ? JSON.parse(textOf()) : null; } catch (_) { json = null; }
          }
          return json;
        },
        arrayBuffer: () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
      };
    };
  }

  // ---------------------------------------------------------------- $store

  function makeStore() {
    const m = new Map();
    return {
      get: (k) => (m.has(k) ? m.get(k) : undefined),
      set: (k, v) => { m.set(k, v); },
      has: (k) => m.has(k),
      remove: (k) => { m.delete(k); },
      delete: (k) => { m.delete(k); },
      getOrSet: (k, f) => { if (!m.has(k)) m.set(k, typeof f === 'function' ? f() : f); return m.get(k); },
      keys: () => Array.from(m.keys()),
      values: () => Array.from(m.values()),
      clear: () => { m.clear(); },
      length: () => m.size,
      watch: () => () => {},
    };
  }

  // ---------------------------------------------------------------- LoadDoc (goquery-style)

  // Not the start of a CSS one: `:first` but never `:first-child`.
  const PSEUDO = /:(containsOwn|contains|eq|first|last|gt|lt|even|odd)(?![\w-])(?:\((["']?)(.*?)\2\))?/;
  const docOrder = (a, b) => (a === b ? 0 : a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1);
  const uniq = (nodes) => Array.from(new Set(nodes));
  const ordered = (nodes) => uniq(nodes).sort(docOrder);

  function splitCommas(sel) {
    const parts = [];
    let depth = 0, quote = null, start = 0;
    for (let i = 0; i < sel.length; i++) {
      const c = sel[i];
      if (quote) { if (c === quote) quote = null; continue; }
      if (c === '"' || c === "'") quote = c;
      else if (c === '(' || c === '[') depth++;
      else if (c === ')' || c === ']') depth--;
      else if (c === ',' && depth === 0) { parts.push(sel.slice(start, i)); start = i + 1; }
    }
    parts.push(sel.slice(start));
    return parts.map((p) => p.trim()).filter(Boolean);
  }
  function qsa(root, sel) {
    try { return Array.from(root.querySelectorAll(sel)); } catch (_) { return []; }
  }
  function applyPseudo(nodes, name, arg) {
    const n = parseInt(arg, 10);
    switch (name) {
      case 'contains': return nodes.filter((e) => (e.textContent || '').includes(arg || ''));
      case 'containsOwn': return nodes.filter((e) => Array.from(e.childNodes).some((c) => c.nodeType === 3 && c.nodeValue.includes(arg || '')));
      case 'eq': return nodes[n < 0 ? nodes.length + n : n] ? [nodes[n < 0 ? nodes.length + n : n]] : [];
      case 'first': return nodes.slice(0, 1);
      case 'last': return nodes.slice(-1);
      case 'gt': return nodes.slice(n + 1);
      case 'lt': return nodes.slice(0, Math.max(0, n));
      case 'even': return nodes.filter((_, i) => i % 2 === 0);
      case 'odd': return nodes.filter((_, i) => i % 2 === 1);
      default: return nodes;
    }
  }
  function selectOne(roots, sel) {
    const m = PSEUDO.exec(sel);
    if (!m) return roots.flatMap((r) => qsa(r, sel));
    let base = sel.slice(0, m.index);
    if (!base || /[\s>+~]$/.test(base)) base += '*';
    let nodes = ordered(roots.flatMap((r) => qsa(r, base)));
    nodes = applyPseudo(nodes, m[1], m[3]);
    const rest = sel.slice(m.index + m[0].length);
    if (!rest.trim()) return nodes;
    if (/^[\s>+~]/.test(rest)) {
      const r = rest.trim();
      return selectOne(nodes, /^[>+~]/.test(r) ? ':scope ' + r : r);
    }
    const mm = /^([^\s>+~]*)([\s\S]*)$/.exec(rest);
    if (mm[1]) nodes = nodes.filter((e) => matches(e, mm[1]));
    return mm[2].trim() ? selectOne(nodes, /^\s*[>+~]/.test(mm[2]) ? ':scope ' + mm[2].trim() : mm[2].trim()) : nodes;
  }
  function select(roots, sel) {
    return ordered(splitCommas(String(sel)).flatMap((part) => selectOne(roots, part)));
  }
  function matches(el, sel) {
    if (!el || el.nodeType !== 1) return false;
    if (!PSEUDO.test(sel)) { try { return el.matches(sel); } catch (_) { return false; } }
    return select([el.ownerDocument], sel).includes(el);
  }

  function countFunction(n) {
    const f = () => n;
    f.valueOf = () => n;
    f.toString = () => String(n);
    return f;
  }

  class DocSelection {
    constructor(nodes, prev, doc) { this._nodes = nodes; this._prev = prev || null; this._doc = doc; }
    _wrap(nodes) { return new DocSelection(ordered(nodes.filter(Boolean)), this, this._doc); }
    /// Without `_wrap`'s sort, for goquery's methods that answer nearest first, or in the selection's own order.
    _keep(nodes) { return new DocSelection(uniq(nodes), this, this._doc); }
    _filterBy(nodes, sel) { return sel == null || sel === '' ? nodes : nodes.filter((e) => matches(e, String(sel))); }
    _test(sel) {
      if (typeof sel === 'function') return (e, i) => { const r = sel(i, new DocSelection([e], this, this._doc)); return !!r; };
      return (e) => matches(e, String(sel));
    }
    get length() { return countFunction(this._nodes.length); }
    size() { return this._nodes.length; }
    find(sel) { return this._wrap(select(this._nodes, sel)); }
    first() { return this._wrap(this._nodes.slice(0, 1)); }
    last() { return this._wrap(this._nodes.slice(-1)); }
    eq(i) { i = Number(i); return this._wrap([this._nodes[i < 0 ? this._nodes.length + i : i]]); }
    text() { return this._nodes.map((n) => n.textContent || '').join(''); }
    html() { const n = this._nodes[0]; return n ? (n.nodeType === 1 ? n.innerHTML : n.textContent) : null; }
    attr(name) {
      const n = this._nodes[0];
      if (!n || n.nodeType !== 1 || !n.hasAttribute(name)) return undefined;
      return n.getAttribute(name);
    }
    attrs() {
      const n = this._nodes[0];
      const out = {};
      if (n && n.nodeType === 1) for (const a of n.attributes) out[a.name] = a.value;
      return out;
    }
    data(name) {
      const n = this._nodes[0];
      if (!n || n.nodeType !== 1) return undefined;
      if (name == null) {
        const out = {};
        for (const a of n.attributes) if (a.name.startsWith('data-')) out[a.name.slice(5)] = a.value;
        return out;
      }
      const v = n.getAttribute('data-' + name);
      return v == null ? undefined : v;
    }
    children(sel) { return this._wrap(this._filterBy(this._nodes.flatMap((n) => Array.from(n.children || [])), sel)); }
    contents() { return new DocSelection(this._nodes.flatMap((n) => Array.from(n.childNodes || [])), this, this._doc); }
    contentsFiltered(sel) { return this._wrap(this._filterBy(this._nodes.flatMap((n) => Array.from(n.childNodes || [])), sel)); }
    parent(sel) { return this._wrap(this._filterBy(this._nodes.map((n) => n.parentElement), sel)); }
    parents(sel) {
      const out = [];
      for (const n of this._nodes) for (let p = n.parentElement; p; p = p.parentElement) out.push(p);
      return this._keep(this._filterBy(out, sel));
    }
    parentsUntil(until, sel) {
      const out = [];
      for (const n of this._nodes) for (let p = n.parentElement; p && !(until && matches(p, until)); p = p.parentElement) out.push(p);
      return this._keep(this._filterBy(out, sel));
    }
    closest(sel) {
      return this._wrap(this._nodes.map((n) => { for (let e = n.nodeType === 1 ? n : n.parentElement; e; e = e.parentElement) if (!sel || matches(e, sel)) return e; return null; }));
    }
    next(sel) { return this._wrap(this._filterBy(this._nodes.map((n) => n.nextElementSibling), sel)); }
    nextAll(sel) {
      const out = [];
      for (const n of this._nodes) for (let s = n.nextElementSibling; s; s = s.nextElementSibling) out.push(s);
      return this._wrap(this._filterBy(out, sel));
    }
    nextUntil(until, sel) {
      const out = [];
      for (const n of this._nodes) for (let s = n.nextElementSibling; s && !(until && matches(s, until)); s = s.nextElementSibling) out.push(s);
      return this._wrap(this._filterBy(out, sel));
    }
    prev(sel) { return this._wrap(this._filterBy(this._nodes.map((n) => n.previousElementSibling), sel)); }
    prevAll(sel) {
      const out = [];
      for (const n of this._nodes) for (let s = n.previousElementSibling; s; s = s.previousElementSibling) out.push(s);
      return this._keep(this._filterBy(out, sel));
    }
    prevUntil(until, sel) {
      const out = [];
      for (const n of this._nodes) for (let s = n.previousElementSibling; s && !(until && matches(s, until)); s = s.previousElementSibling) out.push(s);
      return this._keep(this._filterBy(out, sel));
    }
    siblings(sel) {
      const out = [];
      for (const n of this._nodes) if (n.parentElement) for (const s of n.parentElement.children) if (s !== n) out.push(s);
      return this._wrap(this._filterBy(out, sel));
    }
    filter(sel) { const t = this._test(sel); return this._keep(this._nodes.filter((e, i) => t(e, i))); }
    not(sel) { const t = this._test(sel); return this._keep(this._nodes.filter((e, i) => !t(e, i))); }
    is(sel) { const t = this._test(sel); return this._nodes.some((e, i) => t(e, i)); }
    has(sel) { return this._keep(this._nodes.filter((e) => select([e], sel).length > 0)); }
    each(fn) {
      this._nodes.forEach((n, i) => fn(i, new DocSelection([n], this, this._doc)));
      return undefined;
    }
    map(fn) {
      const results = this._nodes.map((n, i) => fn(i, new DocSelection([n], this, this._doc)));
      if (results.some((r) => r instanceof DocSelection)) {
        return this._wrap(results.flatMap((r) => (r instanceof DocSelection ? r._nodes : [])));
      }
      return results.map((r) => (r == null ? '' : String(r)));
    }
    end() { return this._prev || new DocSelection([], null, this._doc); }
    toArray() { return this._nodes.map((n) => new DocSelection([n], this, this._doc)); }
  }

  const parser = new DOMParser();
  function parse(html) { return parser.parseFromString(String(html == null ? '' : html), 'text/html'); }
  function LoadDoc(html) {
    const doc = parse(html);
    const root = new DocSelection([doc], null, doc);
    const $ = function (selector) {
      if (selector == null) throw new Error('missing argument');
      if (selector instanceof DocSelection) return selector;
      if (selector && typeof selector === 'object' && selector.nodeType) return new DocSelection([selector], root, doc);
      return root.find(String(selector));
    };
    return $;
  }
  function Doc(html) {
    const doc = parse(html);
    return new DocSelection([doc], null, doc);
  }

  // ---------------------------------------------------------------- CryptoJS (Seanime's)

  const C = RealCryptoJS;
  const waOf = (bytes) => C.lib.WordArray.create(bytes);
  function bytesOfWA(wa) {
    const out = new Uint8Array(wa.sigBytes);
    for (let i = 0; i < wa.sigBytes; i++) out[i] = (wa.words[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff;
    return out;
  }
  const sha256 = (b) => bytesOfWA(C.SHA256(waOf(b)));
  const md5 = (b) => bytesOfWA(C.MD5(waOf(b)));
  const adjustKey = (b) => (b.length === 16 || b.length === 24 || b.length === 32 ? b : sha256(b));
  function keyBytes(key) {
    if (typeof key === 'string') return enc8.encode(key);
    if (isBytesLike(key)) return bytesOf(key);
    throw new TypeError('TypeError: key parameter must be a string or an ArrayBuffer');
  }
  function ivBytes(cfg) {
    const iv = bytesOf(cfg.iv);
    if (!isBytesLike(cfg.iv)) throw new TypeError('TypeError: iv parameter must be an ArrayBuffer');
    if (iv.length !== 16) throw new TypeError('TypeError: IV length must be equal to block size (16 bytes for AES)');
    return iv;
  }
  function evp(password, salt) {
    let d = new Uint8Array(0), last = new Uint8Array(0);
    while (d.length < 48) {
      const input = new Uint8Array(last.length + password.length + salt.length);
      input.set(last, 0); input.set(password, last.length); input.set(salt, last.length + password.length);
      last = md5(input);
      const next = new Uint8Array(d.length + last.length);
      next.set(d, 0); next.set(last, d.length);
      d = next;
    }
    return [d.slice(0, 32), d.slice(32, 48)];
  }
  function aes(decrypt, data, key, iv) {
    const cfg = { iv: waOf(iv), mode: C.mode.CBC, padding: C.pad.NoPadding };
    if (decrypt) return bytesOfWA(C.AES.decrypt(C.lib.CipherParams.create({ ciphertext: waOf(data) }), waOf(key), cfg));
    return bytesOfWA(C.AES.encrypt(waOf(data), waOf(key), cfg).ciphertext);
  }
  function wordArray(bytes, iv) {
    return {
      __bytes: bytes,
      iv,
      sigBytes: bytes.length,
      toString(encoder) {
        if (!encoder) return toB64(bytes);
        if (typeof encoder.stringify === 'function') return encoder.stringify(bytes);
        return dec8.decode(bytes);
      },
    };
  }
  const startsSalted = (d) => d.length >= 16 && latin1Of(d.subarray(0, 8)) === 'Salted__';
  const SeanimeCrypto = {
    AES: {
      encrypt(message, key, cfg) {
        if (arguments.length < 2) throw new TypeError('TypeError: AES.encrypt requires at least 2 arguments');
        const k = adjustKey(keyBytes(key));
        const randomIV = !(cfg && cfg.iv != null);
        const iv = randomIV ? crypto.getRandomValues(new Uint8Array(16)) : ivBytes(cfg);
        const plain = enc8.encode(String(message));
        const pad = 16 - (plain.length % 16);
        const padded = new Uint8Array(plain.length + pad);
        padded.set(plain, 0); padded.fill(pad, plain.length);
        let out = aes(false, padded, k, iv);
        if (randomIV) { const joined = new Uint8Array(16 + out.length); joined.set(iv, 0); joined.set(out, 16); out = joined; }
        return wordArray(out, iv);
      },
      decrypt(message, key, cfg) {
        if (arguments.length < 2) throw new TypeError('TypeError: AES.decrypt requires at least 2 arguments');
        const text = message && message.__bytes ? toB64(message.__bytes) : String(message);
        const original = keyBytes(key);
        let k = adjustKey(original);
        let iv, ct;
        if (cfg && cfg.iv != null) {
          iv = ivBytes(cfg);
          ct = fromB64(text, true);
        } else {
          const d = fromB64(text, true);
          if (startsSalted(d)) { [k, iv] = evp(original, d.slice(8, 16)); ct = d.slice(16); }
          else { iv = d.slice(0, 16); ct = d.slice(16); }
        }
        let plain = new Uint8Array(0);
        try {
          if (ct.length && ct.length % 16 === 0) {
            const raw = aes(true, ct, k, iv);
            const pad = raw[raw.length - 1];
            if (pad <= raw.length) plain = raw.slice(0, raw.length - pad);
          }
        } catch (_) { plain = new Uint8Array(0); }
        return wordArray(plain, iv);
      },
    },
    enc: {
      Utf8: { parse: (s) => enc8.encode(String(s == null ? '' : s)), stringify: (b) => dec8.decode(bytesOf(b)) },
      Base64: { parse: (s) => fromB64(s, false), stringify: (b) => toB64(bytesOf(b)) },
      Hex: { parse: (s) => fromHex(s), stringify: (b) => hexOf(bytesOf(b)) },
      Latin1: { parse: (s) => fromLatin1(s), stringify: (b) => latin1Of(bytesOf(b)) },
      Utf16: { parse: (s) => fromUtf16(s, false), stringify: (b) => utf16Of(bytesOf(b), false) },
      Utf16LE: { parse: (s) => fromUtf16(s, true), stringify: (b) => utf16Of(bytesOf(b), true) },
    },
  };

  // ---------------------------------------------------------------- Buffer (Node's, the common part)

  class BufferShim extends Uint8Array {
    static from(x, encoding) {
      let b;
      if (typeof x === 'string') {
        switch (String(encoding || 'utf8').toLowerCase()) {
          case 'base64': case 'base64url': b = fromB64(x, false); break;
          case 'hex': b = fromHex(x); break;
          case 'latin1': case 'binary': case 'ascii': b = fromLatin1(x); break;
          case 'utf16le': case 'ucs2': case 'ucs-2': case 'utf-16le': b = fromUtf16(x, true); break;
          default: b = enc8.encode(x);
        }
      } else if (x && x.type === 'Buffer' && Array.isArray(x.data)) b = Uint8Array.from(x.data);
      else b = bytesOf(x);
      const out = new BufferShim(b.length);
      out.set(b);
      return out;
    }
    static alloc(n, fill) { const b = new BufferShim(n); if (fill != null) b.fill(typeof fill === 'number' ? fill : bytesOf(fill)[0] || 0); return b; }
    static allocUnsafe(n) { return new BufferShim(n); }
    static isBuffer(x) { return x instanceof BufferShim; }
    static byteLength(s, encoding) { return BufferShim.from(s, encoding).length; }
    static concat(list, total) {
      const len = total != null ? total : list.reduce((a, b) => a + b.length, 0);
      const out = new BufferShim(len);
      let off = 0;
      for (const b of list) { out.set(bytesOf(b).subarray(0, len - off), off); off += b.length; if (off >= len) break; }
      return out;
    }
    toString(encoding, start, end) {
      const b = this.subarray(start || 0, end == null ? this.length : end);
      switch (String(encoding || 'utf8').toLowerCase()) {
        case 'base64': return toB64(b);
        case 'base64url': return toB64(b).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
        case 'hex': return hexOf(b);
        case 'latin1': case 'binary': case 'ascii': return latin1Of(b);
        case 'utf16le': case 'ucs2': case 'ucs-2': case 'utf-16le': return utf16Of(b, true);
        default: return dec8.decode(b);
      }
    }
    toJSON() { return { type: 'Buffer', data: Array.from(this) }; }
    equals(other) { const o = bytesOf(other); return o.length === this.length && this.every((v, i) => v === o[i]); }
  }

  // ---------------------------------------------------------------- ChromeDP (hidden WebKit pages)

  const chromeListeners = {};
  function cleanOptions(opts) {
    const out = {};
    if (!opts || typeof opts !== 'object') return out;
    for (const k of ['timeout', 'waitDuration']) if (Number(opts[k]) > 0) out[k] = Number(opts[k]);
    for (const k of ['userAgent', 'waitSelector']) if (typeof opts[k] === 'string' && opts[k]) out[k] = opts[k];
    return out;
  }
  function makeChromeDP(ext) {
    const call = async (op, args) => {
      const a = await post('bocchiChrome', Object.assign({ ext, op }, args));
      if (a && a.error) throw new Error(a.error);
      return a ? a.value : null;
    };
    const png = (b64) => fromB64(b64);
    const browser = (id) => ({
      id,
      navigate: (url) => call('navigate', { browser: id, url: String(url) }).then(() => undefined),
      waitVisible: (s) => call('waitVisible', { browser: id, selector: String(s) }).then(() => undefined),
      waitReady: (s) => call('waitReady', { browser: id, selector: String(s) }).then(() => undefined),
      click: (s) => call('click', { browser: id, selector: String(s) }).then(() => undefined),
      sendKeys: (s, text) => call('sendKeys', { browser: id, selector: String(s), text: String(text) }).then(() => undefined),
      evaluate: (js) => call('evaluate', { browser: id, script: String(js) }),
      innerHTML: (s) => call('innerHTML', { browser: id, selector: String(s) }),
      outerHTML: (s) => call('outerHTML', { browser: id, selector: String(s) }),
      text: (s) => call('text', { browser: id, selector: String(s) }),
      attribute: (s, name) => call('attribute', { browser: id, selector: String(s), name: String(name) }),
      screenshot: (s) => call('screenshot', { browser: id, selector: String(s) }).then(png),
      fullScreenshot: () => call('fullScreenshot', { browser: id }).then(png),
      sleep: (ms) => new Promise((resolve) => setTimeout(resolve, Math.max(0, Number(ms) || 0))),
      close: () => { delete chromeListeners[id]; return call('close', { browser: id }).then(() => undefined); },
      listenTarget: (cb) => {
        (chromeListeners[id] = chromeListeners[id] || { target: [], browser: [] }).target.push(cb);
        call('listen', { browser: id }).catch(() => {});
      },
      listenBrowser: (cb) => {
        (chromeListeners[id] = chromeListeners[id] || { target: [], browser: [] }).browser.push(cb);
        call('listen', { browser: id }).catch(() => {});
      },
      executeCDP: (method, params) => call('executeCDP', { browser: id, method: String(method), params: params && typeof params === 'object' ? params : {} }),
    });
    return {
      newBrowser: async (opts) => browser(await call('newBrowser', { options: cleanOptions(opts) })),
      scrape: (url, opts) => call('scrape', { url: String(url), options: cleanOptions(opts) }),
      screenshot: (url, opts) => call('screenshotPage', { url: String(url), options: cleanOptions(opts) }).then(png),
      evaluate: (url, js, opts) => call('evaluatePage', { url: String(url), script: String(js), options: cleanOptions(opts) }),
    };
  }

  // ---------------------------------------------------------------- the rest of Seanime's globals

  function $toBytes(raw) {
    if (typeof raw === 'string') return enc8.encode(raw);
    if (isBytesLike(raw)) return Uint8Array.from(bytesOf(raw));
    throw new Error('$toBytes: unsupported type');
  }
  function $toString(raw, max) {
    let b = typeof raw === 'string' ? enc8.encode(raw) : bytesOf(raw);
    if (Number(max) > 0) b = b.subarray(0, Number(max));
    return dec8.decode(b);
  }
  function $sleep(ms) {
    // Seanime's is synchronous; a page can only wait for it by spinning. Capped.
    const end = Date.now() + Math.min(Math.max(0, Number(ms) || 0), 10000);
    while (Date.now() < end) { /* wait */ }
  }

  function makeEnv(ext, prefs) {
    return {
      fetch: makeFetch(ext),
      console: makeConsole(ext),
      LoadDoc,
      Doc,
      CryptoJS: SeanimeCrypto,
      Buffer: BufferShim,
      ChromeDP: makeChromeDP(ext),
      $store: makeStore(),
      $getUserPreference: (name) => (Object.prototype.hasOwnProperty.call(prefs, name) ? prefs[name] : undefined),
      $toBytes,
      $toString,
      $toError: (raw) => (raw instanceof Error ? raw : new Error(String(raw))),
      $sleep,
      $isOffline: () => !navigator.onLine,
      $arrayOf: () => [],
      $unmarshal: (data) => (typeof data === 'string' ? JSON.parse(data) : data),
      // Answered at once by the page's UI delegate (`SeanimeHabari`), with BocchiPlayer's anitomy.
      $habari: {
        parse(name) {
          const answer = window.prompt('bocchi:habari', String(name == null ? '' : name));
          if (answer == null) throw new Error('$habari is not available.');
          return JSON.parse(answer);
        },
      },
    };
  }

  // ---------------------------------------------------------------- loading and calling providers

  const providers = {};

  function transpile(code) {
    if (!sucrase) throw new Error('TypeScript support did not load.');
    return sucrase.transform(code, { transforms: ['typescript'], disableESTransforms: true }).code;
  }

  window.__seanime = {
    transpile,
    /// Makes the provider; answers its `getSettings()` as JSON.
    load(id, code, isTypeScript, prefsJSON) {
      let js = code;
      if (isTypeScript) {
        try { js = transpile(code); } catch (e) { throw new Error('The TypeScript could not be converted: ' + describe(e)); }
      }
      const env = makeEnv(id, JSON.parse(prefsJSON || '{}'));
      const names = Object.keys(env);
      let factory;
      try {
        factory = new Function(...names, js + '\n;return (typeof Provider !== "undefined") ? new Provider() : null;');
      } catch (e) {
        throw new Error('The code could not be read: ' + describe(e));
      }
      const provider = factory(...names.map((n) => env[n]));
      if (!provider) throw new Error('The code defines no Provider class.');
      providers[id] = provider;
      const settings = typeof provider.getSettings === 'function' ? provider.getSettings() : null;
      return JSON.stringify(settings || { episodeServers: [], supportsDub: false });
    },
    /// Calls one of the provider's methods with JSON arguments; answers `{ok}` or `{error}` as JSON.
    async call(id, method, argsJSON) {
      const provider = providers[id];
      if (!provider) return JSON.stringify({ error: 'The provider is not loaded.' });
      const fn = provider[method];
      if (typeof fn !== 'function') return JSON.stringify({ error: 'The provider has no ' + method + '.' });
      try {
        const result = await fn.apply(provider, JSON.parse(argsJSON || '[]'));
        return JSON.stringify({ ok: result === undefined ? null : result });
      } catch (e) {
        return JSON.stringify({ error: describe(e) });
      }
    },
    unload(id) { delete providers[id]; },
    chromeEvent(browserId, kind, event) {
      const lists = chromeListeners[browserId];
      if (!lists) return;
      for (const cb of lists[kind] || []) {
        try { cb(event); } catch (_) { /* a listener's own error */ }
      }
    },
  };
})();
