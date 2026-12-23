// One round for soak.sh: plays Thumper for a while, quits it and looks at a few of Steam's pages. Answers with what it saw.
(async () => {
  const app = 356400, wait = (s) => new Promise((r) => setTimeout(r, s * 1000)), page = SteamUIStore.WindowStore.GamepadUIMainWindowInstance;
  const status = () => appStore.GetAppOverviewByAppID(app).display_status;
  const until = async (f, s) => { const t = Date.now(); while (!f()) { if (Date.now() - t > s * 1000) return "never"; await wait(0.2); } return ((Date.now() - t) / 1000).toFixed(1) + " s"; };
  if (status() === 4) return "a game is running";
  page.Navigate("/library/app/" + app);
  await wait(1);
  SteamClient.Apps.RunGame(String(app), "", -1, 100);
  const started = await until(() => status() === 4, 20);
  await wait(15);
  if (status() !== 4) return "started in " + started + ", but ended by itself";
  SteamClient.Apps.TerminateApp(String(app), false);
  const ended = await until(() => status() !== 4, 15);
  await wait(2);
  for (const at of ["/library/home", "/library", "/settings/controller", "/downloads", "/library/app/" + app]) { page.Navigate(at); await wait(1.5); }
  return "started in " + started + ", ended in " + ended;
})()
