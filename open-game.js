(async()=>{if(!App.m_CurrentUser.bIsOfflineMode){SteamClient.User.GoOffline();await new Promise(r=>setTimeout(r,7000))}
const w=SteamUIStore.GetFocusedWindowInstance();w.Navigator.App(356400);return "offline: "+App.m_CurrentUser.bIsOfflineMode})()
