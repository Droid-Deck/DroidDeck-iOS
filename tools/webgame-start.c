#include <windows.h>
#include <stdio.h>

static void str(HKEY key, const char *sub, const char *name, const char *value) {
    RegSetKeyValueA(key, sub, name, REG_SZ, value, (DWORD)strlen(value)+1);
}

static int finished(DWORD code) {
    char message[128]={0};
    snprintf(message,sizeof(message),"exit_%lu",code);
    HANDLE file=CreateFileA("C:\\ddsteam.bin",GENERIC_WRITE,0,NULL,CREATE_ALWAYS,FILE_ATTRIBUTE_TEMPORARY|FILE_FLAG_DELETE_ON_CLOSE,NULL);
    if (file!=INVALID_HANDLE_VALUE) {
        DWORD n;
        WriteFile(file,message,sizeof(message),&n,NULL);
        CloseHandle(file);
    }
    return (int)code;
}

static DWORD run(char *command, const char *folder) {
    STARTUPINFOA si = {.cb=sizeof(si)};
    PROCESS_INFORMATION pi = {0};
    if (!CreateProcessA(NULL,command,NULL,NULL,FALSE,0,NULL,folder,&si,&pi)) return GetLastError();
    WaitForSingleObject(pi.hProcess,INFINITE);
    DWORD code=1;
    GetExitCodeProcess(pi.hProcess,&code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return code;
}

int main(void) {
    const char *steam = "Software\\Valve\\Steam";
    const char *active = "Software\\Valve\\Steam\\ActiveProcess";
    const char *folder = "C:\\files";
    DWORD pid = GetCurrentProcessId();
    str(HKEY_LOCAL_MACHINE,steam,"InstallPath",folder);
    str(HKEY_CURRENT_USER,steam,"SteamPath",folder);
    str(HKEY_CURRENT_USER,steam,"SteamExe","C:\\files\\steam.exe");
    str(HKEY_CURRENT_USER,active,"SteamClientDll","C:\\files\\lsteamclient.dll");
    RegSetKeyValueA(HKEY_CURRENT_USER,active,"pid",REG_DWORD,&pid,sizeof(pid));
    char app[12], exe[128], cmd[MAX_PATH];
    FILE *launch=fopen("C:\\files\\ddlaunch.ini","r");
    if (!launch || fscanf(launch,"%11[0-9] %127[A-Za-z0-9.]",app,exe)!=2) return finished(2);
    fclose(launch);
    // The .NET launcher needs Wine Mono, which the web image omits.
    if (!strcmp(app,"219150") && !stricmp(exe,"HotlineMiami.exe"))
        strcpy(exe,"HotlineMiami_Original.exe");
    snprintf(cmd,sizeof(cmd),"C:\\files\\%s",exe);
    SetEnvironmentVariableA("SteamAppId",app);
    SetEnvironmentVariableA("SteamGameId",app);
    SetEnvironmentVariableA("SteamPath",folder);
    SetEnvironmentVariableA("PATH","C:\\windows\\system32;C:\\windows;C:\\files");
    if (!strcmp(app,"48000")) {
        const char *dx="C:\\files\\DirectX_Redist";
        char setup[]="C:\\files\\DirectX_Redist\\DXSETUP.exe /silent";
        if (GetFileAttributesA("C:\\windows\\limbo-dx.done")==INVALID_FILE_ATTRIBUTES) {
            DWORD result=run(setup,dx);
            if (result) return finished(result);
            FILE *done=fopen("C:\\windows\\limbo-dx.done","w");
            if (done) fclose(done);
        }
        str(HKEY_CURRENT_USER,"Software\\Wine\\DllOverrides","d3dcompiler_43","native,builtin");
        str(HKEY_CURRENT_USER,"Software\\Wine\\DllOverrides","d3dx9_43","native,builtin");
    }
    DWORD code=run(cmd,folder);
    printf("Game exited %lu\n",code);
    return finished(code);
}
