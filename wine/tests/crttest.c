// Variables that the C and C++ libraries export, as an x86_64 program gets them. A library runs from a copy of its image here,
// and what it sets up is in that copy: an address in the image itself stays empty (std::cout was, and Unreal games that print
// with it crashed). Built by build.sh here; prints "ok" or "FAILED" for each.
#include <windows.h>
#include <stdio.h>

int main(int argc, char **argv) {
    static const char *const names[] = {
        "?cout@std@@3V?$basic_ostream@DU?$char_traits@D@std@@@1@A",
        "?cerr@std@@3V?$basic_ostream@DU?$char_traits@D@std@@@1@A",
        "?clog@std@@3V?$basic_ostream@DU?$char_traits@D@std@@@1@A",
        "?cin@std@@3V?$basic_istream@DU?$char_traits@D@std@@@1@A",
        "?wcout@std@@3V?$basic_ostream@_WU?$char_traits@_W@std@@@1@A",
    };
    HMODULE cpp = LoadLibraryA("msvcp140.dll"), c = LoadLibraryA("msvcrt.dll");
    if (!cpp || !c) { printf("crttest: a library is missing\n"); return 1; }
    for (int i = 0; i < 5; i++) {
        void **stream = (void **)(void *)GetProcAddress(cpp, names[i]);  // begins with its table of virtual bases
        printf("crttest: %.8s %s\n", names[i] + 1, stream && *stream ? "ok" : "FAILED");
    }
    int (*args)(int *, char ***, char ***, int, void *) = (void *)GetProcAddress(c, "__getmainargs");
    int count = 0, mode = 0, *exported = (void *)GetProcAddress(c, "__argc");
    char **list = NULL, **variables = NULL;
    if (args) args(&count, &list, &variables, 0, &mode);
    printf("crttest: msvcrt __argc %s (%d, %d)\n", exported && *exported == count && count == argc ? "ok" : "FAILED",
           exported ? *exported : -1, count);
    printf("crttest: done\n");
    fflush(stdout);
    return 0;
}
