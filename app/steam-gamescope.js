// Runs in Steam's own page, after steam-play.js. On SteamOS Steam talks to its compositor, gamescope, and offers what that can do in the menu for
// performance. Valve's Mac client has the menu and stores its settings, but not the parts that ask and tell the compositor: SteamClient.System.Perf,
// SteamClient.System.DisplayManager and the service Gamescope. These are here, with the app's own compositor behind them (app/Gamescope.m). SCREEN comes
// from App.m: the display's size in pixels and its refresh rate. A client that has one of these itself keeps it.
(() => {
  const system = window.SteamClient?.System, wire = window.steamPlay?.wire;
  if (!system || !wire || window.steamGamescope) return;
  const { put, float } = wire, NONE = "769";  // 769 is Steam itself: the settings for all games
  const bytes = (out) => new Uint8Array(out), from64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

  // Fields of CMsgSystemPerfSettingsGlobal and ...PerApp, as the page has them
  const G = { rate: 1, overlay: 4, level: 5, overSteam: 6, advanced: 7, brightness: 22 }, A = { sharpness: 9, profile: 14, filter: 24, scaler: 25 };
  const GLOBAL = { [G.overlay]: 2, [G.level]: 0, [G.overSteam]: 0, [G.advanced]: 1 }, APP = { [A.sharpness]: 3, [A.filter]: 1, [A.scaler]: 1 };
  // The client's own settings that belong to a game's profile too
  const SHARED = { gamescope_app_target_framerate: 21002, gamescope_disable_framelimit: 21004, gamescope_allow_tearing: 21009 };
  const set = (name, value) => SteamClient.Settings.SetSetting(btoa(String.fromCharCode(...put(SHARED[name], +value, []))));

  // The app keeps this: the page's own storage is written late, and loses the last changes when the app is closed.
  const kept = { global: {}, apps: {}, sizes: {}, ...SCREEN.kept };
  kept.apps[NONE] ??= { app: {} };
  let last;
  const save = () => { const now = JSON.stringify(kept); if (now !== last) console.debug("gamescope-kept " + (last = now)); };

  const running = () => String(window.SteamUIStore?.MainRunningAppID || NONE);
  const active = () => kept.apps[running()]?.on ? running() : NONE;
  const app = () => ({ ...APP, ...kept.apps[active()].app }), all = () => ({ ...GLOBAL, ...kept.global });
  const client = () => window.settingsStore?.m_ClientSettings || {};

  const FLOATS = [G.rate, G.brightness], settings = (values, floats = []) => Object.entries(values).reduce((out, [n, v]) => (floats.includes(+n) ? float : put)(+n, v, out), []);
  const real = (v) => new Float32Array(new Uint32Array([Number(v || 0)]).buffer)[0], number = (n, v) => FLOATS.includes(+n) ? real(v) : Number(v);
  const rates = [];
  for (let k = 1; SCREEN.hz / k >= 10; k++) if (SCREEN.hz % k === 0) rates.unshift(SCREEN.hz / k);

  // What the menu shows
  const listeners = new Set(), told = { page: "", app: "" };
  const state = () => {
    const limits = [], both = [], out = [];
    put(3, 0, limits); put(4, 5, limits); put(7, 1, limits);
    for (const r of rates) put(13, r, limits);
    for (const f of [1, 2, 3]) put(26, f, limits);
    for (const s of [1, 2, 3, 4, 5]) put(27, s, limits);
    put(30, 1, limits);  // one slider for the frame limit, as on SteamOS since 3.6
    put(1, settings(all(), FLOATS), both);
    put(2, settings({ ...app(), [A.profile]: +(active() !== NONE) }), both);
    put(1, limits, out); put(2, both, out); put(3, Number(running()), out); put(4, Number(active()), out);
    return bytes(out);
  };
  // What the compositor does: gamescope's numbers begin at 0, Steam's at 1. "Sharp" is SGSR there, and FSR where that cannot be.
  const FILTERS = [0, 0, 1, 5], SCALERS = [0, 0, 1, 2, 3, 4];
  let night = null, blur = null;
  const wanted = () => {
    const a = app(), g = all(), c = client();
    return {
      fps: c.gamescope_disable_framelimit ? 0 : c.gamescope_app_target_framerate || 0, filter: FILTERS[a[A.filter]] ?? 0, scaler: SCALERS[a[A.scaler]] ?? 0,
      sharpness: a[A.sharpness], level: g[G.overlay] === 2 ? g[G.level] : 0, overSteam: !!g[G.overSteam], sizes: kept.sizes, night, blur,
    };
  };
  const tell = () => {
    const s = state(), page = String(s), now = JSON.stringify(wanted());
    if (page !== told.page) { told.page = page; for (const f of listeners) f(s); }
    if (now !== told.app) console.debug("gamescope " + (told.app = now));
  };

  // The settings of a game's profile are put into the client when the game is the one in front, and the others when it is not any more.
  let profile;
  // Without a limit of the player's it is the display's own rate, as on SteamOS.
  const STANDARD = { gamescope_app_target_framerate: SCREEN.hz, gamescope_disable_framelimit: 0, gamescope_allow_tearing: 0 };
  const shared = () => Object.fromEntries(Object.keys(SHARED).map((k) => [k, client()[k]]));
  const change = () => {
    const now = active();
    if (!Object.keys(client()).length) return;
    if (!client().gamescope_app_target_framerate) set("gamescope_app_target_framerate", SCREEN.hz);
    if (profile === undefined) profile = kept.profile ?? NONE;  // a game's settings may still be there from the last time
    if (now === profile) { kept.apps[now].shared = shared(); }
    else {
      const want = kept.apps[now].shared;
      profile = kept.profile = now;
      if (want) for (const k in SHARED) if (want[k] !== undefined && want[k] !== client()[k]) set(k, want[k]);
    }
    save();
  };

  system.Perf ??= {
    RegisterForStateChanges: (f) => { listeners.add(f); setTimeout(() => f(state())); return { unregister: () => listeners.delete(f) }; },
    RegisterForDiagnosticInfoChanges: () => ({ unregister() {} }),
    UpdateSettings: (message) => {
      const m = wire.fields(from64(message)), to = m[1] === undefined ? active() : String(m[1]), delta = m[3] ? wire.fields(m[3]) : {};
      const mine = kept.apps[to] ??= { app: {} }, per = delta[2] ? wire.fields(delta[2]) : {};
      if (m[2]) { mine.app = {}; if (to === active()) for (const k in SHARED) set(k, STANDARD[k]); }
      if (delta[1]) for (const [n, v] of Object.entries(wire.fields(delta[1]))) kept.global[n] = number(n, v);
      if (per[A.profile] !== undefined && to !== NONE) {
        if (per[A.profile] && !mine.on) { mine.app = { ...app(), ...mine.app }; mine.shared ??= shared(); }
        mine.on = !!Number(per[A.profile]);
      }
      delete per[A.profile];
      for (const [n, v] of Object.entries(per)) mine.app[n] = Number(v);
      change(); save(); tell();
      return Promise.resolve({ result: 1 });
    },
  };

  // The display. Games start at 720p unless the player chooses another size for them, as they do at the size of a Deck's screen there.
  const size = (w, h) => put(2, h, put(1, w, []));
  const display = () => {
    const mode = put(4, SCREEN.hz, put(3, SCREEN.high, put(2, SCREEN.wide, put(1, 1, [])))), d = [];
    put(1, 1, d); put(2, "iPhone", d); put(3, "iPhone", d); put(4, 1, d); put(5, 1, d); put(6, 1, d); put(10, 1, d); put(11, mode, d); put(13, SCREEN.hz, d);
    // Steam believes a display to be the device's own only from a compositor that can switch modes. There is one mode here.
    return bytes(put(5, size(1280, 720), put(4, size(SCREEN.wide, SCREEN.high), put(2, 1, put(1, d, [])))));
  };
  const ok = () => Promise.resolve({ result: 1 });
  system.DisplayManager ??= {
    RegisterForStateChanges: () => ({ unregister() {} }), GetState: () => Promise.resolve({ result: 1, reply: display().buffer }),
    SetMode: ok, ClearModeOverride: ok, SetCompatibilityMode: ok, SetGamescopeInternalResolution: ok,
  };

  const info = put(3, "internal", put(2, "iPhone", put(1, "Apple", [])));
  for (const r of rates) put(5, r, info);
  put(4, SCREEN.hz, info);
  wire.services["Gamescope.GetState#1"] = () => put(1, put(6, 1, put(5, info, put(4, 1, put(1, 1, [])))), []);
  wire.services["Gamescope.SetBlurParams#1"] = (body) => {
    const b = wire.fields(body);
    blur = b[1] ? { radius: Number(b[2] || 0), ms: Number(b[3] || 0) } : null;
    tell();
    return [];
  };
  // Night mode, which the client itself keeps, and turns on and off by its schedule. Steam makes three numbers of it for gamescope, which multiplies the
  // red, green and blue of the whole display (calcNightModeMult there).
  const at_night = (message) => {
    const s = wire.fields(new Uint8Array(message)), hue = real(s[12]) / 60, much = Math.min(real(s[13]) * real(s[11]) ** real(s[14]), 1);
    night = s[10] ? [5, 3, 1].map((n) => (n + hue) % 6).map((k) => +(1 - much * Math.max(0, Math.min(k, 4 - k, 1))).toFixed(4)) : null;
    tell();
  };

  // The size of a game's screen, for its next start: its own if the player has turned that on for this display, else the one for all games.
  const look = (d) => {
    const own = d.bOverrideInternalResolution && d.strResolutionOverride !== "Default" ? d.strResolutionOverride : null;
    const chosen = d.bOverrideInternalResolution ? own || client().gamescope_game_resolution_global : null;
    const now = chosen === "Native" ? SCREEN.wide + "x" + SCREEN.high : /^\d+x\d+$/.test(chosen || "") ? chosen : undefined;
    if (kept.sizes[d.unAppID] === now) return;
    if (now) kept.sizes[d.unAppID] = now; else delete kept.sizes[d.unAppID];
    save(); tell();
  };
  const ready = setInterval(() => {
    if (!window.settingsStore?.m_ClientSettings || !SteamClient.Apps) return;
    clearInterval(ready);
    const apps = SteamClient.Apps, register = apps.RegisterForAppDetails;
    apps.RegisterForAppDetails = (id, f) => register.call(apps, id, (d) => { if (d) look(d); f(d); });
    system.RegisterForSettingsChanges?.(at_night);
    SteamClient.Settings.RegisterForSettingsChanges(() => setTimeout(() => { change(); tell(); }));
    setInterval(() => { change(); tell(); }, 1000);
  }, 500);
  window.steamGamescope = { state, wanted, kept: () => kept };
})();
