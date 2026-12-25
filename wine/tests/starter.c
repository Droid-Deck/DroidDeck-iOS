// starter <program> [arguments...]: starts a program and waits for it, and then, as Proton's steam.exe does at the end of a game, until only the processes that
// Windows itself needs are left. The app starts every program from steam.exe, so a test that begins with a 32-bit or ARM64 program gets other system libraries
// than a game does; with this first, it gets the same ones. Built by build.sh here.
#include <windows.h>
#include <stdio.h>
#include <string.h>

int wmain(int argc, wchar_t **argv) {
    if (argc < 2) return 1;
    wchar_t line[4096] = L"";
    for (int i = 1; i < argc; i++) {
        size_t n = wcslen(line);
        swprintf(line + n, 4096 - n, wcschr(argv[i], L' ') ? L"%ls\"%ls\"" : L"%ls%ls", n ? L" " : L"", argv[i]);
    }
    STARTUPINFOW start = {sizeof start};
    PROCESS_INFORMATION child = {0};
    if (!CreateProcessW(argv[1], line, NULL, NULL, FALSE, 0, NULL, NULL, &start, &child)) {
        printf("starter: could not start it (%lu)\n", GetLastError());
        return 1;
    }
    DWORD code = 1;
    WaitForSingleObject(child.hProcess, INFINITE);
    GetExitCodeProcess(child.hProcess, &code);

    typedef LONG (WINAPI *set_information)(HANDLE, int, void *, ULONG);
    set_information set = (set_information)(void *)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtSetInformationProcess");
    HANDLE only_system = NULL;
    if (set && !set(GetCurrentProcess(), 1000 /* ProcessWineMakeProcessSystem */, &only_system, sizeof(HANDLE *)) && only_system)
        WaitForSingleObject(only_system, INFINITE);
    return code;
}
