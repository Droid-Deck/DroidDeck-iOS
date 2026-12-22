// The page side of Valve's web helper. Runs in the outer page; every Steam browser and window is a same-origin frame.
// Steam registers its SteamClient functions by name; calls, promises and callbacks travel as Valve's own protobufs.
(() => {
  if (window.top !== window) {
    // Inside a frame: take the SteamClient made for this browser before the page's own scripts run.
    const own = window.frameElement?.__browser;
    if (own) window.parent.__adopt(window, own);
    return;
  }
  const CMD = {
    BrowserCreate: 3, BrowserRemove: 6, ExecuteJavaScript: 18, JSExecuteCallback: 33, JSExecutePromise: 34, JSRaiseException: 35,
    JSRegisterMethod: 36, JSReleaseCallback: 37, PopupCreated: 43, PostURL: 45, Reload: 46, SetLocalFileRequestMapping: 60,
    BrowserCreateResponse: 91, BrowserReady: 93, BrowserResized: 94, FinishedRequest: 102, JSMethodCall: 113, PopupHTMLWindow: 124,
    Close: 96, BringWindowToFront: 90, HideWindow: 108, ShowWindow: 139, SetForegroundWindow: 132,
  };
  const names = Object.fromEntries(Object.entries(CMD).map(([k, v]) => [v, k]));
  const KIND = { FUNCTION: 1, CALLBACK: 2, PROMISE: 3 };
  const native = (m) => window.webkit.messageHandlers.host.postMessage(m);
  // Steam's own login lines name the account.
  const log = (text) => { if (!/Login: On/.test(text)) native({ log: String(text).slice(0, 600) }); };

  // ---- protobuf
  const utf8 = new TextDecoder(), toUtf8 = new TextEncoder();
  const fromB64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
  const toB64 = (u) => { let s = ''; for (let i = 0; i < u.length; i += 8192) s += String.fromCharCode(...u.subarray(i, i + 8192)); return btoa(s); };
  function read(u) {
    const f = {};
    let p = 0;
    const varint = () => { let v = 0n, s = 0n; for (;;) { const b = u[p++]; v |= BigInt(b & 127) << s; if (b < 128) return v; s += 7n; } };
    while (p < u.length) {
      const tag = Number(varint()), n = tag >> 3, wire = tag & 7;
      let v;
      if (wire === 0) v = varint();
      else if (wire === 1) { v = u.slice(p, p + 8); p += 8; }
      else if (wire === 5) { v = u.slice(p, p + 4); p += 4; }
      else { const len = Number(varint()); v = u.subarray(p, p + len); p += len; }
      (f[n] ??= []).push(v);
    }
    return f;
  }
  const str = (v) => (v ? utf8.decode(v[0]) : '');
  const num = (v) => (v ? Number(v[0]) : 0);
  class Writer {
    parts = [];
    varint(v) { let n = BigInt.asUintN(64, BigInt(v)); const o = []; do { let b = Number(n & 127n); n >>= 7n; if (n) b |= 128; o.push(b); } while (n); this.parts.push(o); return this; }
    int(field, v) { return this.varint(field << 3).varint(v); }
    double(field, v) { this.varint((field << 3) | 1); this.parts.push(new Uint8Array(new Float64Array([v]).buffer)); return this; }
    bytes(field, u) { this.varint((field << 3) | 2).varint(u.length); this.parts.push(u); return this; }
    string(field, s) { return this.bytes(field, toUtf8.encode(s)); }
    done() {
      const out = new Uint8Array(this.parts.reduce((n, p) => n + p.length, 0));
      let at = 0;
      for (const p of this.parts) { out.set(p, at); at += p.length; }
      return out;
    }
  }
  const send = (cmd, browser, w) => native({ cmd, browser, body: toB64(w.done()) });

  // ---- values
  const functions = new Map();
  let nextFunction = 1;
  const keep = (entry) => { functions.set(nextFunction, entry); return nextFunction++; };
  // Buffers must be made by the frame's own window: Steam's code checks them with instanceof.
  function toValue(u, win) {
    const f = read(u);
    if (f[1]) return f[1][0] !== 0n;
    if (f[2]) return Number(BigInt.asIntN(32, f[2][0]));
    if (f[3]) return Number(f[3][0]);
    if (f[4]) return new DataView(f[4][0].buffer, f[4][0].byteOffset).getFloat64(0, true);
    if (f[5]) return utf8.decode(f[5][0]);
    if (f[12]) { const b = new win.Uint8Array(f[12][0].length); b.set(f[12][0]); return b.buffer; }
    if (num(f[8])) return win.Array.from(f[9] || [], (x) => toValue(x, win));
    if (num(f[10])) return Object.fromEntries((f[11] || []).map((p) => { const q = read(p); return [str(q[1]), q[2] ? toValue(q[2][0], win) : null]; }));
    return null;
  }
  const isBuffer = (v) => /ArrayBuffer\]$/.test(Object.prototype.toString.call(v));
  function fromValue(v, seen) {
    const w = new Writer();
    if (typeof v === 'boolean') w.int(1, v ? 1 : 0);
    else if (typeof v === 'number') {
      if (Number.isInteger(v) && v >= -2147483648 && v <= 2147483647 && !Object.is(v, -0)) w.int(2, v);
      else if (Number.isInteger(v) && v > 0 && v <= 4294967295) w.int(3, v);
      else w.double(4, v);
    } else if (typeof v === 'string') w.string(5, v);
    else if (typeof v === 'bigint') w.string(5, String(v));
    else if (typeof v === 'function') { const id = keep({ run: v }); seen?.push(id); w.int(6, id); }
    else if (v == null) { /* an empty value is null */ }
    else if (isBuffer(v)) w.bytes(12, new Uint8Array(v));
    else if (ArrayBuffer.isView(v)) w.bytes(12, new Uint8Array(v.buffer, v.byteOffset, v.byteLength));
    else if (Array.isArray(v) || typeof v.length === 'number') { w.int(8, 1); for (const x of Array.from(v)) w.bytes(9, fromValue(x, seen)); }
    else {
      w.int(10, 1);
      for (const [k, x] of Object.entries(v)) w.bytes(11, new Writer().string(1, k).bytes(2, fromValue(x, seen)).done());
    }
    return w.done();
  }

  // ---- SteamClient
  const browsers = new Map(); // browser number -> { frame, client, methods, name }
  const calls = (window.__calls = {});
  const errors = (window.__errors = []);
  const screenInfo = () => ({
    nUsableLeft: 0, nUsableTop: 0, nUsableWidth: innerWidth, nUsableHeight: innerHeight,
    nFullLeft: 0, nFullTop: 0, nFullWidth: innerWidth, nFullHeight: innerHeight,
    flHorizontalScale: 1, flVerticalScale: 1, strDisplayName: 'iPhone',
  });
  // What Valve's helper answers itself, without asking Steam.
  const LOCAL = `Browser.AddWordToDictionary Browser.ClearAllBrowsingData Browser.ClearHistory Browser.CloseDevTools Browser.GetBrowserID
    Browser.GetSpellingSuggestions Browser.GetSteamBrowserID Browser.HideCursorUntilMouseEvent Browser.InspectElement Browser.NotifyUserActivation
    Browser.OpenDevTools Browser.Paste Browser.RemoveAllBackstackEntries Browser.ReplaceMisspelling Browser.RestartJSContext
    Input.EnableControllerAnalogInputMessages Input.RegisterForControllerAnalogInputMessages Input.RegisterForControllerInputMessages
    Input.RegisterForKeyboardDeviceChanges Input.RegisterForTouchMenuInputMessages Input.RegisterForTouchMenuMessages
    Input.RegisterForUIVisualization OpenVR.SetOverlayInteractionAffordance OpenVR.TriggerOverlayHapticEffect
    Browser.SetBackgroundThrottlingDisabled Browser.SetPendingFilePath Browser.SetTouchGesturesToCancel Browser.StartDownload
    BrowserView.Create BrowserView.CreatePopup BrowserView.Destroy BrowserView.PostMessageToParent BrowserView.RegisterForMessageFromParent
    Window.BringToFront Window.Close Window.DefaultMonitorHasFullscreenWindow Window.GetDefaultMonitorDimensions Window.GetMousePositionDetails
    Window.GetWindowDetails Window.GetWindowDimensions Window.GetWindowRestoreDetails Window.HideWindow Window.IsWindowMaximized
    Window.IsWindowMinimized Window.MarkLastFocused Window.Minimize Window.MoveTo Window.MoveToLocation Window.PositionWindowRelative
    Window.ProcessShuttingDown Window.ResizeTo Window.RestoreWindowSizeAndPosition Window.SetComposition Window.SetHideOnClose
    Window.SetKeyFocus Window.SetMaxSize Window.SetMinSize Window.SetModal Window.SetResizeGrip Window.SetWindowFlashing Window.SetWindowIcon
    Window.ShowWindow Window.ToggleFullScreen Window.ToggleMaximize _internal.BInGpuFallbackMode _internal.GetBrowserProcessDetails
    _internal.GetDisplayScaleFactors _internal.IsDebuggingEnabled _internal.RequestDisableGpu _internal.SetDevMode
    _internal.SetForceDeviceScaleFactor _internal.SetRightToLeftMode`.split(/\s+/);
  const absorb = () => new Proxy({}, { get: (t, k) => (k === 'then' || typeof k === 'symbol' ? undefined : (t[k] ??= () => undefined)) });
  const local = {
    'Browser.GetBrowserID': (b) => b,
    'Browser.GetSteamBrowserID': (b) => b,
    'BrowserView.Create': () => absorb(),
    'BrowserView.CreatePopup': () => ({ strCreateURL: 'about:blank', browserView: absorb() }),
    'Window.GetDefaultMonitorDimensions': async () => screenInfo(),
    'Window.GetWindowDimensions': async () => ({ x: 0, y: 0, width: innerWidth, height: innerHeight }),
    'Window.GetWindowRestoreDetails': async () => '',
    'Window.IsWindowMaximized': async () => true,
    'Window.IsWindowMinimized': async () => false,
    'Window.DefaultMonitorHasFullscreenWindow': async () => false,
    'Window.Close': (b) => closeBrowser(b),
    'Window.HideWindow': (b) => show(b, false),
    'Window.ShowWindow': (b) => show(b, true),
    'Window.BringToFront': (b) => raise(b),
    '_internal.BInGpuFallbackMode': () => false,
    '_internal.IsDebuggingEnabled': () => false,
    '_internal.GetDisplayScaleFactors': async () => ({ flDisplayScaleFactor: 1, flBrowserScaleFactor: 1 }),
    '_internal.GetBrowserProcessDetails': async () => ({}),
  };
  const place = (client, name, f) => {
    const path = name.replace(/^SteamClient[.]/, '').split('.');
    const last = path.pop();
    path.reduce((o, k) => (o[k] ??= {}), client)[last] = f;
  };
  function invoke(browser, name, kind, args) {
    calls[name] = (calls[name] || 0) + 1;
    const used = [];
    const values = args.map((a) => fromValue(a, used));
    let result;
    if (kind === KIND.PROMISE)
      result = new Promise((resolve, reject) => {
        // Steam takes a promise as an object with two functions and calls one of them once.
        const ids = [];
        const once = (settle) => (...a) => { for (const id of ids) functions.delete(id); settle(...a); };
        const pair = { resolve: once(resolve), reject: once(reject) };
        for (const k of ['resolve', 'reject']) ids.push(keep({ run: pair[k], ...pair, waiting: k === 'resolve' && name }));
        const w = new Writer().int(10, 1);
        ['resolve', 'reject'].forEach((k, i) => w.bytes(11, new Writer().string(1, k).bytes(2, new Writer().int(6, ids[i]).done()).done()));
        values.push(w.done());
      });
    const w = new Writer().int(1, browser).int(2, browser).string(3, name);
    for (const v of values) w.bytes(4, v);
    send(CMD.JSMethodCall, browser, w);
    if (kind !== KIND.CALLBACK) return result;
    return { unregister() {
      for (const id of used.splice(0)) {
        functions.delete(id);
        send(CMD.JSReleaseCallback, browser, new Writer().int(1, browser).int(2, browser).int(3, id));
      }
    } };
  }
  const register = (b, name, kind) => {
    if (b.methods.has(name)) return;
    b.methods.set(name, kind);
    place(b.client, name, (...args) => invoke(b.id, name, kind, args));
  };
  function newBrowser(id, name, frame) {
    const b = { id, name, frame, client: {}, methods: new Map() };
    for (const n of LOCAL) place(b.client, n, (...a) => { calls[n] = (calls[n] || 0) + 1; return (local[n] || (() => (/RegisterFor/.test(n) ? { unregister() {} } : undefined)))(id, ...a); });
    browsers.set(id, b);
    return b;
  }

  // ---- Steam's local sockets, carried by the app
  const sockets = new Map();
  let nextSocket = 1;
  const socketClass = (w) => class extends w.EventTarget {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3;
    CONNECTING = 0; OPEN = 1; CLOSING = 2; CLOSED = 3;
    readyState = 0; bufferedAmount = 0; binaryType = 'blob'; protocol = ''; extensions = '';
    onopen = null; onmessage = null; onclose = null; onerror = null;
    constructor(url) {
      super();
      this.url = String(url);
      this.id = nextSocket++;
      sockets.set(this.id, this);
      native({ ws: this.id, open: this.url });
    }
    emit(e) { this['on' + e.type]?.call(this, e); this.dispatchEvent(e); }
    got(kind, data) {
      if (kind === 'open') { this.readyState = 1; this.emit(new w.Event('open')); return; }
      if (kind === 'close') {
        if (this.readyState === 3) return;
        const failed = this.readyState === 0;
        this.readyState = 3;
        sockets.delete(this.id);
        if (failed) this.emit(new w.Event('error'));
        this.emit(new w.CloseEvent('close', { code: failed ? 1006 : 1000, wasClean: !failed }));
        return;
      }
      const bytes = w.Uint8Array.from(atob(data), (c) => c.charCodeAt(0));
      const value = kind === 'text' ? utf8.decode(bytes) : this.binaryType === 'arraybuffer' ? bytes.buffer : new w.Blob([bytes]);
      this.emit(new w.MessageEvent('message', { data: value }));
    }
    send(d) {
      const text = typeof d === 'string';
      const u = text ? toUtf8.encode(d) : isBuffer(d) ? new Uint8Array(d) : new Uint8Array(d.buffer, d.byteOffset, d.byteLength);
      native({ ws: this.id, data: toB64(u), text });
    }
    close() { if (this.readyState < 2) { native({ ws: this.id, close: true }); this.got('close'); } }
  };
  window.__ws = (id, kind, data) => sockets.get(id)?.got(kind, data);

  // ---- frames
  const addIdle = (w) => {
    w.requestIdleCallback ??= (run) => w.setTimeout(() => run({ didTimeout: false, timeRemaining: () => 10 }), 1);
    w.cancelIdleCallback ??= (id) => w.clearTimeout(id);
  };
  const prepare = (w) => {
    addIdle(w);
    const Local = socketClass(w), Web = w.WebSocket;
    w.WebSocket = new Proxy(Web, {
      construct: (t, [url, ...rest]) => (/^ws:[/][/](localhost|127[.]0[.]0[.]1)[:/]/.test(url) ? new Local(url) : new Web(url, ...rest)),
    });
    for (const side of ['width', 'height', 'availWidth', 'availHeight'])
      Object.defineProperty(w.screen, side, { configurable: true, get: () => (/width/i.test(side) ? innerWidth : innerHeight) });
    const plain = () => { if (w.document?.documentElement) w.document.documentElement.style.webkitTextSizeAdjust = '100%'; };
    plain();
    setTimeout(plain, 1000);
  };
  const newFrame = (id, layer) => {
    const f = document.createElement('iframe');
    f.__browser = id;
    f.style.cssText = `position:fixed;inset:0;width:100%;height:100%;border:0;z-index:${layer}`;
    return f;
  };
  const note = (w, name) => {
    w.addEventListener('error', (e) => problem(name + ': ' + ((e.error ? e.error.message + ' ' + e.error.stack : e.message) || e.target?.src || e.target?.href)), true);
    w.addEventListener('unhandledrejection', (e) => problem(name + ' rejected: ' + (e.reason?.stack ? e.reason.message + ' ' + e.reason.stack : e.reason)));
  };
  // WebKit leaves the padding of an absolutely placed box out of a picture's percentage height, Chromium counts it.
  // Steam's covers sit in boxes that are all padding, already stretched by top and bottom, so the padding can go.
  const unsquash = (w) => w.document.addEventListener('load', ({ target: i }) => {
    const box = i.parentElement;
    if (i.tagName !== 'IMG' || !box?.offsetHeight || i.offsetHeight) return;
    const c = w.getComputedStyle(box);
    if (c.position !== 'absolute' || !parseFloat(c.paddingTop) || w.getComputedStyle(i).position !== 'absolute') return;
    const tall = box.offsetHeight;
    box.style.paddingTop = '0';
    if (box.offsetHeight !== tall) box.style.paddingTop = '';
  }, true);
  let lines = 0;
  const listen = (w) => {
    unsquash(w);
    for (const level of ['log', 'warn', 'error', 'info']) {
      const own = w.console[level];
      w.console[level] = function (...a) {
        if (lines++ < 150) log(`${level}: ` + a.map((x) => (typeof x === 'string' ? x : x?.stack ? x.message + ' @ ' + x.stack.slice(0, 160) : JSON.stringify(x)?.slice(0, 200) || '')).join(' ').slice(0, 420));
        return own.apply(this, a);
      };
    }
  };
  const problem = (t) => { errors.push(t); if (errors.length <= 40) log('page error ' + t); };
  let top = 100, nextBrowser = 1;
  const raise = (id) => { const f = browsers.get(id)?.frame; if (f) f.style.zIndex = ++top; };
  const show = (id, on) => { const f = browsers.get(id)?.frame; if (f) f.style.visibility = on ? '' : 'hidden'; };
  function closeBrowser(id) {
    const b = browsers.get(id);
    if (!b) return;
    browsers.delete(id);
    b.frame.contentWindow?.dispatchEvent(new Event('beforeunload'));
    b.frame.contentWindow?.dispatchEvent(new Event('unload'));
    b.frame.remove();
    send(CMD.Close, id, new Writer().int(1, id));
  }

  window.__adopt = (w, id) => {
    const b = browsers.get(id);
    if (!b) return;
    w.SteamClient = b.client;
    prepare(w);
    note(w, b.name || 'browser ' + id);
    listen(w);
    w.open = (url, name, features) => openPopup(id, url, name, features);
  };
  function openPopup(parent, url, name, features) {
    const id = nextBrowser++;
    const f = newFrame(id, ++top);
    const b = newBrowser(id, name || '', f);
    for (const [n, k] of browsers.get(parent)?.methods || []) register(b, n, k);
    document.body.appendChild(f);
    const w = f.contentWindow;
    window.__adopt(w, id);
    w.close = () => closeBrowser(id);
    const q = new URLSearchParams(String(url).split('?')[1] || '');
    const wide = innerWidth, tall = innerHeight;
    log(`window ${id} opened: ${name} flags ${q.get('createflags')}`);
    send(CMD.PopupHTMLWindow, parent, new Writer().int(1, parent).string(2, String(url || 'about:blank')).int(3, 0).int(4, 0)
      .int(5, wide).int(6, tall).int(7, id).int(8, 1).string(9, name || '').int(12, Number(q.get('createflags')) || 0));
    setTimeout(() => w.postMessage('popup-created', '*'), 0);
    return w;
  }

  // ---- messages from Steam
  const load = (b, url) => {
    if (!url || url === b.url) return;
    b.url = url;
    log(`browser ${b.id} loads ${url.split('?')[0]}`);
    b.frame.src = url;
    if (!b.frame.isConnected) document.body.appendChild(b.frame);
    b.frame.onload = () => send(CMD.FinishedRequest, b.id, new Writer().int(1, b.id).string(2, url).string(3, b.frame.contentDocument?.title || ''));
  };
  const windowOf = (f, id) => (browsers.get(num(f[1])) || browsers.get(id))?.frame.contentWindow || window;
  const on = {
    BrowserCreate(f) {
      const id = nextBrowser++;
      const b = newBrowser(id, '', newFrame(id, id));
      log(`browser ${id} created, type ${num(f[10])}`);
      send(CMD.BrowserCreateResponse, id, new Writer().int(1, id).int(2, num(f[1])));
      send(CMD.BrowserReady, id, new Writer().int(1, id));
      if (f[14]) setTimeout(() => load(b, str(f[14])), 300);
    },
    BrowserRemove(f, id) { browsers.get(id)?.frame.remove(); browsers.delete(id); },
    PostURL(f, id) { const b = browsers.get(id); if (b) load(b, str(f[2])); },
    Reload(f, id) { browsers.get(id)?.frame.contentWindow.location.reload(); },
    ExecuteJavaScript(f, id) { browsers.get(id)?.frame.contentWindow?.eval(str(f[2])); },
    JSRegisterMethod(f, id) { const b = browsers.get(id || num(f[1])); if (b) register(b, str(f[2]), num(f[3])); },
    JSExecuteCallback(f, id) { functions.get(num(f[3]))?.run(...(f[4] || []).map((v) => toValue(v, windowOf(f, id)))); },
    JSExecutePromise(f, id) {
      const p = functions.get(num(f[3]));
      if (!p?.resolve) return;
      if (f[4]) p.reject(str(f[4]));
      else p.resolve(f[5] ? toValue(f[5][0], windowOf(f, id)) : undefined);
    },
    JSReleaseCallback(f) { functions.delete(num(f[3])); },
    JSRaiseException(f) { problem('Steam: ' + str(f[3])); },
    SetLocalFileRequestMapping(f) {
      const routes = (f[4] || []).map(read).map((r) => {
        const a = r[5] ? read(r[5][0]) : {};
        return { url: str(r[1]), path: str(r[2]), remote: str(a[2]), spare: str(a[3]) };
      });
      native({ base: str(f[3]), routes });
    },
  };
  const unknown = {};
  window.__host = (list) => {
    for (const [cmd, browser, body] of list) {
      const name = names[cmd];
      if (!on[name]) { if (!(unknown[cmd] = (unknown[cmd] || 0) + 1, unknown[cmd] > 1)) log(`message ${cmd} for ${browser}, ${body.length * 0.75 | 0} bytes, not handled`); continue; }
      try { on[name](read(fromB64(body)), browser); } catch (e) { problem(name + ': ' + (e.stack || e)); }
    }
  };
  window.__status = () => JSON.stringify({
    browsers: [...browsers.values()].map((b) => [b.id, b.name, b.methods.size, (b.frame.contentDocument?.body?.innerText || '').slice(0, 160)]),
    calls: Object.keys(calls).length > 40 ? Object.keys(calls).length : calls,
    waiting: [...functions.values()].map((f) => f.waiting).filter(Boolean).slice(0, 40), errors: errors.length,
  });
  addEventListener('DOMContentLoaded', () => native({ ready: true }));
})();
