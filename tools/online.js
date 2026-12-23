(async()=>{SteamClient.User.GoOnline();await new Promise(r=>setTimeout(r,12000));return JSON.stringify([App.cm?.m_bConnected,App.m_CurrentUser?.bIsOfflineMode])})()
