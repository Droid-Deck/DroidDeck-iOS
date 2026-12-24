// Windows games that are not from Steam and that the app has copied (OwnGames.m; OWN is what is still to be done). They are added and removed as Steam's own
// "Add a Non-Steam Game" does it, except that OWN.mac stands in for the game at first (OwnGames.m).
(() => {
  const SHORTCUT = 1 << 30, within = (path) => path.slice(path.lastIndexOf("/Documents/Games/"));  // the app's folder has another name after an update
  if (!OWN.add?.length && !OWN.remove?.length) return;
  const details = (apps, app) => new Promise((done) => {
    const late = setTimeout(done, 3000), r = apps.RegisterForAppDetails(app, (d) => { clearTimeout(late); setTimeout(() => r.unregister()); done(d); });
  });
  const ready = setInterval(async () => {
    const apps = window.SteamClient?.Apps;
    if (!apps?.AddShortcut || !(window.App?.GetServicesInitialized?.() ?? true) || !window.appStore?.allApps?.length) return;
    clearInterval(ready);
    const there = [];
    for (const a of appStore.allApps.filter((a) => a.app_type === SHORTCUT)) there.push([a.appid, (await details(apps, a.appid))?.strShortcutExe ?? ""]);
    for (const [at] of OWN.remove ?? []) {
      for (const [app, exe] of there) if (exe.includes(at)) apps.RemoveShortcut(app);
      console.debug("own-game " + JSON.stringify({ done: "remove", at }));
    }
    for (const [name, at] of OWN.add ?? []) {
      if (!there.some(([, exe]) => exe.includes(within(at)))) {
        const app = await apps.AddShortcut(name, OWN.mac, "", OWN.mac).catch(() => 0);
        if (!app) continue;
        apps.SetShortcutExe(app, `"${at}"`);
        apps.SetShortcutStartDir(app, `"${at.slice(0, at.lastIndexOf("/"))}"`);
        apps.SetShortcutName(app, name);
        apps.SpecifyCompatTool(app, TOOLS[0][0]);
      }
      console.debug("own-game " + JSON.stringify({ done: "add", at }));
    }
  }, 1000);
})();
