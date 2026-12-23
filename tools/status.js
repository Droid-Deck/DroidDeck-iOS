(()=>{const o=appStore.GetAppOverviewByAppID(356400);return JSON.stringify({s:o.display_status,run:SteamUIStore.RunningApps.map(a=>a.appid)})})()
