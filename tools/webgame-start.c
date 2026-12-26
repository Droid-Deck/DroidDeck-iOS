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
    SetEnvironmentVariableA("SteamAppId","3480");
    SetEnvironmentVariableA("SteamGameId","3480");
    SetEnvironmentVariableA("SteamPath",folder);
    SetEnvironmentVariableA("PATH","C:\\windows\\system32;C:\\windows;C:\\files");
    STARTUPINFOA si = {.cb=sizeof(si)};
    PROCESS_INFORMATION pi = {0};
    char cmd[] = "C:\\files\\Peggle.exe";
    if (!CreateProcessA(NULL,cmd,NULL,NULL,FALSE,0,NULL,folder,&si,&pi)) {
        printf("Peggle launch error %lu\n",GetLastError());
        return finished(1);
    }
    WaitForSingleObject(pi.hProcess,INFINITE);
    DWORD code=1;
    GetExitCodeProcess(pi.hProcess,&code);
    printf("Peggle exited %lu\n",code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return finished(code);
}
