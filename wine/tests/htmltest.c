// Windows' HTML engine, which installers and launchers use: making a document loads it (Wine Gecko). Built by build.sh here; prints "ok" or "FAILED".
#include <windows.h>
#include <stdio.h>

int main(void) {
    static const GUID document = {0x25336920, 0x03f9, 0x11cf, {0x8f, 0xd0, 0x00, 0xaa, 0x00, 0x68, 0x6f, 0x13}};
    static const GUID unknown = {0, 0, 0, {0xc0, 0, 0, 0, 0, 0, 0, 0x46}};
    char data[MAX_PATH] = "";
    GetEnvironmentVariableA("WINEDATADIR", data, sizeof data);
    printf("htmltest: WINEDATADIR %s\n", data);
    fflush(stdout);
    CoInitialize(NULL);
    IUnknown *made = NULL;
    HRESULT r = CoCreateInstance(&document, NULL, CLSCTX_INPROC_SERVER, &unknown, (void **)&made);
    printf("htmltest: document %s (%08lx), engine %s\n", SUCCEEDED(r) ? "ok" : "FAILED", r, GetModuleHandleA("xul.dll") ? "ok" : "FAILED");
    printf("htmltest: done\n");
    fflush(stdout);
    return 0;
}
