// Runs in Steam's own page. A Mac client keeps compatibility tools and applies them, but does not answer its page's question which ones there are
// (CompatManager.GetCompatTools), so the choice stays empty. Here that question is answered, with Steam's own calls behind it. Should a later client
// answer it itself, this script stays out of the way. TOOLS comes from App.m: [[name, title], ...], the first is the default.
(() => {
  if (window.steamPlay || !window.WebSocket) return;
  const QUESTION = "CompatManager.GetCompatTools#1", CHOICE = "CompatManager.SpecifyCompatTool#1", CHANGED = "CompatManager.NotifyStateChanged#1";
  const REQUEST = 146, RESPONSE = 147, PROBE = 0x7ffffffffffffff0n, own = new Set(TOOLS.map(([name]) => name));
  const state = window.steamPlay = { answered: undefined, waiting: [] };

  // Rarely the page is quicker than the client, asks it for something that is not there yet, and stays empty. Loading it again helps.
  addEventListener("error", (e) => {
    const tries = +sessionStorage.steamPlay || 0;
    if (!/Unknown method/.test(e.message) || window.SteamUIStore || tries > 4) return;
    sessionStorage.steamPlay = tries + 1;
    setTimeout(() => location.reload(), 500);
  });

  // The page learns from its address what it runs on. With Linux there, as on SteamOS, it has its settings for compatibility tools, and with gamescope,
  // SteamOS's compositor, it is made to be shown over games: see-through where it paints nothing, with its menus in the same window.
  if (location.search.includes("PLATFORM=macos")) history.replaceState(null, "", location.href.replace("PLATFORM=macos", "PLATFORM=linux&IN_GAMESCOPE=true"));

  // With a controller, a Mac client wants to install a driver for Remote Play, which an iPhone cannot have.
  if (window.SteamClient?.RemotePlay) SteamClient.RemotePlay.RegisterForInputDriverPrompt = () => ({ unregister() {} });

  // Protocol buffers, as far as these messages need them
  const text = new TextEncoder(), read = new TextDecoder();
  const number = (n, out) => { n = BigInt(n); do { const b = Number(n & 127n); n >>= 7n; out.push(n ? b | 128 : b); } while (n); };
  const put = (field, value, out) => {
    if (typeof value === "bigint") { out.push(...head(field, 1)); for (let i = 0n; i < 8n; i++) out.push(Number(value >> 8n * i & 255n)); }
    else if (typeof value === "number") { out.push(...head(field, 0)); number(value, out); }
    else { const b = typeof value === "string" ? text.encode(value) : value; out.push(...head(field, 2)); number(b.length, out); for (const x of b) out.push(x); }
    return out;
  };
  const head = (field, kind) => { const out = []; number(field * 8 + kind, out); return out; };
  const parse = (b) => {
    const fields = {};
    let i = 0;
    const next = () => { let r = 0n, s = 0n, x; do { x = b[i++]; r |= BigInt(x & 127) << s; s += 7n; } while (x & 128); return r; };
    while (i < b.length) {
      const key = Number(next()), kind = key & 7;
      let v;
      if (kind === 0) v = next();
      else if (kind === 2) { const n = Number(next()); v = b.subarray(i, i += n); }
      else { const n = kind === 1 ? 8 : 4; v = 0n; for (let j = 0; j < n; j++) v |= BigInt(b[i + j]) << BigInt(8 * j); i += n; }
      fields[key >> 3] ??= v;
    }
    return fields;
  };
  const message = (type, header, body) => {
    const out = new Uint8Array(8 + header.length + body.length), view = new DataView(out.buffer);
    view.setUint32(0, (0x80000000 | type) >>> 0, true);
    view.setUint32(4, header.length, true);
    out.set(header, 8);
    out.set(body, 8 + header.length);
    return out.buffer;
  };
  const open = (data) => {
    const b = data instanceof ArrayBuffer ? new Uint8Array(data) : ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : null;
    if (!b || b.length < 8) return null;
    const n = new DataView(b.buffer, b.byteOffset).getUint32(4, true);
    return n > b.length - 8 ? null : { header: parse(b.subarray(8, 8 + n)), body: b.subarray(8 + n) };
  };
  const string = (b) => b ? read.decode(b) : "";
  // For steam-gamescope.js: the same with fractions, and services of the client's that are answered here
  const float = (field, value, out) => { out.push(...head(field, 5), ...new Uint8Array(new Float32Array([value]).buffer)); return out; };
  const services = {};
  state.wire = { put, float, fields: parse, services };

  const details = (app) => new Promise((done) => {
    let at;
    const end = (d) => { clearTimeout(late); done(d); setTimeout(() => at?.unregister()); };
    const late = setTimeout(end, 3000);
    at = SteamClient.Apps.RegisterForAppDetails(app, end);
  });
  const usual = () => own.has(settingsStore.settings?.strCompatTool) ? settingsStore.settings.strCompatTool : TOOLS[0][0];
  const tools = async (app) => {
    const d = app ? await details(app) : null, active = app ? d?.strCompatToolName : usual(), out = [];
    for (const [name, title] of TOOLS) put(1, put(4, +(name === active), put(3, +(name === usual()), put(2, title, put(1, name, [])))), out);
    if (app) { put(3, d?.nCompatToolPriority >= 250 ? active : "", out); put(4, usual(), out); } else put(3, usual(), out);
    return out;
  };
  const answer = async (socket, m, send) => {
    const app = Number(parse(m.body)[1] ?? 0n);
    let body = [];
    if (m.name === QUESTION) body = await tools(app);
    else {
      const name = string(parse(m.body)[2]);
      if (app) SteamClient.Apps.SpecifyCompatTool(app, name);
      else SteamClient.Settings.SpecifyGlobalCompatTool(name || TOOLS[0][0]);
    }
    send(message(RESPONSE, put(13, 1, put(11, m.header[10], [])), body));
    if (m.name === CHOICE) setTimeout(() => send(message(REQUEST, put(12, CHANGED, []), [])), 500);
  };

  const real = WebSocket.prototype.send;
  WebSocket.prototype.send = function (data) {
    const m = open(data);
    m && (m.name = string(m.header[12]));
    if (m && services[m.name]) {
      const reply = message(RESPONSE, put(13, 1, put(11, m.header[10], [])), services[m.name](m.body));
      return void setTimeout(() => this.dispatchEvent(new MessageEvent("message", { data: reply })));
    }
    if (!m || m.name !== QUESTION && m.name !== CHOICE || state.answered) return real.call(this, data);
    const mine = () => answer(this, m, (b) => this.dispatchEvent(new MessageEvent("message", { data: b }))).catch((e) => console.error("Steam Play:", e));
    if (state.answered === false) return void mine();
    state.waiting.push((theirs) => theirs ? real.call(this, data) : mine());
    if (state.waiting.length > 1) return;
    // The first time, the client is asked under a number of our own.
    const decide = (theirs) => { this.removeEventListener("message", heard); clearTimeout(late); state.answered = theirs; for (const f of state.waiting.splice(0)) f(theirs); };
    const heard = (e) => { const r = open(e.data); if (r?.header[11] === PROBE) decide(r.header[13] === 1n || !string(r.header[14]).startsWith("no handler")); };
    const late = setTimeout(() => decide(false), 3000);
    this.addEventListener("message", heard);
    const header = put(12, QUESTION, put(10, PROBE, []));
    if (m.header[9]) put(9, string(m.header[9]), header);
    real.call(this, message(REQUEST, header, []));
  };

  // Which app is in front. A Mac's client says "the desktop" for one that it did not see start as a Mac program, though it lists the game's window.
  // gamescope says which game it is.
  const DESKTOP = 413080, ui = SteamClient.System?.UI, front = ui?.RegisterForFocusChangeEvents;
  if (front) ui.RegisterForFocusChangeEvents = (f) => front.call(ui, (e) => {
    const game = e?.focusedApp?.appid === DESKTOP && e.rgFocusable?.find((w) => w.pid === e.focusedApp.pid && w.appid !== DESKTOP);
    f(game ? { ...e, focusedApp: { ...e.focusedApp, appid: game.appid } } : e);
  });

  // A running game. SteamOS's compositor learns from this page whether the game, Steam over the game or Steam alone is to be seen. The page says so on
  // every system, and here the app hears it through the console (CefHost.m). The menu lists the game as on SteamOS, where Steam draws over games itself.
  let binding;
  setInterval(() => {
    const store = window.SteamUIStore, page = store?.WindowStore?.GamepadUIMainWindowInstance, screen = page?.BrowserWindow?.SteamClient?.Window;
    // Steam can replace a page but reuse its window. Restore only hooks we own.
    if (binding?.current()) return;
    binding?.detach();
    binding = undefined;
    if (!screen || screen.steamPlay) return;
    const compose = screen.SetComposition;
    let pending;
    const current = () => binding?.current === current && window.SteamUIStore === store &&
      store.WindowStore?.GamepadUIMainWindowInstance === page &&
      page.BrowserWindow?.SteamClient?.Window === screen;
    const scope = store.ScopeRunningApps, run = store.SetRunningApp;
    binding = { current, detach() {
      if (screen.SetComposition === wrappedCompose) screen.SetComposition = compose;
      if (store.ScopeRunningApps === wrappedScope) store.ScopeRunningApps = scope;
      if (store.SetRunningApp === wrappedRun) store.SetRunningApp = run;
      if (state.resume === resume) state.resume = () => {};
      screen.steamPlay = false;
    } };
    screen.steamPlay = true;
    page.VirtualKeyboardManager?.IsShowingVirtualKeyboard?.Subscribe((open) => current() && console.debug("keyboard " + +open));
    // When a game has started, Steam goes to its page for a running game once it looks again. What it says before that would show for a moment.
    const wrappedCompose = screen.SetComposition = (now, ...rest) => {
      setTimeout(() => { if (current()) store.OnGameRunStateChanged(); });
      // An A → B → A transition must not revive the first A timer.
      if (pending?.state !== now) {
        const ticket = pending = { state: now };
        setTimeout(() => {
          if (pending !== ticket) return;
          pending = undefined;
          if (current()) console.debug("composition " + now);
        }, now < 2 ? 0 : 80);
      }
      return compose.call(screen, now, ...rest);
    };
    const resume = state.resume = () => {
      if (!current()) return;
      page.MenuStore.CloseSideMenus();
      store.NavigateToRunningApp();
    };
    // Steam takes a game for running as long as it knows a window of it, and nobody tells it here that the window is gone.
    const wrappedScope = store.ScopeRunningApps = function () {
      if (!current()) return scope.call(this);
      for (const app of [...this.m_runningAppIDs]) if (![1, 2, 4].includes(appStore.GetAppOverviewByAppID(app)?.display_status)) {
        page.CompositionStateStore.m_mapFocusableApps.delete(app);
        this.WindowStore.RemoveRunningAppWindowIDs(app);
      }
      return scope.call(this);
    };
    const wrappedRun = store.SetRunningApp = function (app) { run.call(this, app); if (current() && this.MainRunningApp?.appid === app && this.MainRunningApp.display_status === 4) state.resume(); };
  }, 1000);

  // Only Windows games run here. So the default tool is for all of them, also for those that Steam would take a Linux edition of.
  const choose = (d) => {
    if (d?.nCompatToolPriority < 250 && d.vecPlatforms?.includes("windows") && !own.has(d.strCompatToolName)) SteamClient.Apps.SpecifyCompatTool(d.unAppID, usual());
  };
  const ready = setInterval(() => {
    if (!window.settingsStore?.settings || !window.SteamClient?.Apps) return;
    clearInterval(ready);
    if (!own.has(settingsStore.settings.strCompatTool)) SteamClient.Settings.SpecifyGlobalCompatTool(TOOLS[0][0]);
    const apps = SteamClient.Apps, register = apps.RegisterForAppDetails;
    apps.RegisterForAppDetails = (app, f) => register.call(apps, app, (d) => { choose(d); f(d); });
  }, 500);
})();
