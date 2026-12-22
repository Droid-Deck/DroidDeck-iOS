// Stands in for the SteamClient object Valve's Chromium process gives its pages. Calls are counted in __calls.
(() => {
  const calls = (globalThis.__calls = {});
  const errors = (globalThis.__errors = []);
  addEventListener('error', (e) => errors.push('error: ' + (e.error?.stack || e.message || e.target?.src || e.target?.href)), true);
  addEventListener('unhandledrejection', (e) => errors.push('rejected: ' + (e.reason?.stack || e.reason)));
  const DESKTOP_LOGIN = 6;
  const WAITING_FOR_CREDENTIALS = 1;
  const handle = { unregister() {} };
  const screenInfo = () => ({
    nUsableLeft: 0, nUsableTop: 0, nUsableWidth: innerWidth, nUsableHeight: innerHeight,
    nFullLeft: 0, nFullTop: 0, nFullWidth: innerWidth, nFullHeight: innerHeight,
    flHorizontalScale: 1, flVerticalScale: 1, strDisplayName: 'iPhone',
  });
  const address = (name) =>
    name === 'WebAPI' ? 'https://api.steampowered.com/' :
    name === 'ChatRoot' ? 'https://steamcommunity.com/chat/' :
    /^(Help|Support)/.test(name) ? 'https://help.steampowered.com/' :
    /^(Community|Steam|User|Group|Workshop|Trade|Market)/.test(name) ? 'https://steamcommunity.com/' :
    'https://store.steampowered.com/';
  const known = {
    'Auth.GetLocalHostname': async () => 'iPhone',
    'Auth.IsSecureComputer': async () => true,
    'Auth.GetRefreshInfo': async () => ({ reason: 1 }),
    'Auth.GetSteamGuardData': async () => '',
    'Auth.SetLoginToken': async (token, account) => {
      const r = await __native('login', { token, account });
      return { result: r.result ?? 2, message: r.message ?? '' };
    },
    'User.GetLoginUsers': async () => [],
    'User.GetStartupUserChooserState': async () => 0,
    'User.RegisterForLoginStateChange': (cb) => {
      setTimeout(() => cb('', WAITING_FOR_CREDENTIALS, 1, 0, 0, '', false), 0);
      return handle;
    },
    'UI.GetDesiredSteamUIWindows': async () => [{ unID: 1, unPID: 0, nBrowserID: -1, appid: 0, windowType: DESKTOP_LOGIN }],
    'UI.RegisterDesiredSteamUIWindowsChanged': (cb) => { setTimeout(cb, 0); return handle; },
    'UI.GetUIMode': async () => 7,
    'Window.GetDefaultMonitorDimensions': async () => screenInfo(),
    'System.Audio.GetDevices': async () => ({ activeOutputDeviceId: 0, activeInputDeviceId: 0, overrideOutputDeviceId: 0, overrideInputDeviceId: 0, vecDevices: [] }),
    'System.Audio.GetApps': async () => ({ rgApps: [], apps: [] }),
    'SharedConnection.AllocateSharedConnection': async () => 1,
    'SharedConnection.RegisterOnLogonInfoChanged': (h, cb) => {
      setTimeout(() => cb({ bLoggedOn: false, eUniverse: 1, strCommunityImagesURL: '', strUserCountry: 'US', strSteamid: '' }), 0);
      return handle;
    },
    'WebUITransport.GetTransportInfo': async () => ({
      nMaximumMsgSizeBytes: 67108864, portSteamUI: 1, authKeySteamUI: '', portClientdll: 1, authKeyClientdll: '',
    }),
    'Parental.RegisterForParentalSettingsChanges': (cb) => {
      setTimeout(() => cb({ ever_enabled: false, locked: false, settings: new ArrayBuffer(0) }), 0);
      return handle;
    },
    'URL.GetSteamURLList': async (names) => Object.fromEntries(names.map((n) => [n, { url: address(n), feature: 0 }])),
    'SharedConnection.SendMsgAndAwaitBinaryResponse': async (h, packet) => (await __carry(packet)).buffer,
    'SharedConnection.SendMsgAndAwaitResponse': async (h, packet) => __toBase64(await __carry(packet)),
    'System.GetOSType': async () => -102,
    'System.GetSystemInfo': async () => ({ nSteamVersion: 1797451042, sOSName: 'iPhone', sOSCodename: '', sOSVersionId: '', sOSVariantId: '', sOSBuildId: '', sSteamAPI: '', sSteamBuildDate: '', sBIOSVersion: '' }),
    'Browser.GetBrowserID': () => 1,
    ...globalThis.__bridge,
  };
  const call = (name) => (...args) => {
    calls[name] = (calls[name] || 0) + 1;
    if (known[name]) return known[name](...args);
    if (/[.](Register|Add.*Listener)/.test(name)) return handle;
    return Promise.resolve(undefined);
  };
  const group = (path) => new Proxy(function () {}, {
    get: (t, k) => typeof k === 'symbol' || k === 'then' ? undefined : (t[k] ??= group(path ? path + '.' + k : k)),
    apply: (t, self, args) => call(path)(...args),
    has: () => true,
  });
  globalThis.SteamClient = group('');

  // A short status for the app's log, so a page that stays empty can be explained.
  if (globalThis.webkit?.messageHandlers?.steam) {
    setTimeout(() => {
      const text = (__windows[0]?.w.document?.body?.innerText || '').length;
      __native('log', { text: `windows ${__windows.length}, text ${text}, calls ${Object.keys(calls).length}, carried ${__carried.join(' ')}` });
      for (const e of errors.slice(0, 6)) __native('log', { text: e.slice(0, 300) });
    }, 8000);
  }

  // Safari 18 has no requestIdleCallback.
  const addIdle = (w) => {
    w.requestIdleCallback ??= (run) => w.setTimeout(() => run({ didTimeout: false, timeRemaining: () => 10 }), 1);
    w.cancelIdleCallback ??= (id) => w.clearTimeout(id);
  };
  addIdle(globalThis);

  // Steam's windows become full-size frames of this one page.
  globalThis.__windows = [];
  globalThis.open = (url, name, features) => {
    const f = document.createElement('iframe');
    f.name = name || '';
    f.style.cssText = 'position:fixed;inset:0;width:100%;height:100%;border:0;z-index:' + (1000 + __windows.length);
    document.body.appendChild(f);
    const w = f.contentWindow;
    w.SteamClient = SteamClient;
    addIdle(w);
    w.close = () => f.remove();
    w.addEventListener('error', (e) => errors.push('window ' + name + ': ' + (e.error?.stack || e.message)));
    // iOS always reports the upright screen size and enlarges some text.
    for (const side of ['width', 'height', 'availWidth', 'availHeight'])
      Object.defineProperty(w.screen, side, { get: () => (/width/i.test(side) ? innerWidth : innerHeight) });
    const plainText = () => { w.document.documentElement.style.webkitTextSizeAdjust = '100%'; };
    plainText();
    setTimeout(plainText, 1000);
    setTimeout(() => w.postMessage('popup-created', '*'), 0);
    __windows.push({ url, name, features, w });
    return w;
  };
})();
