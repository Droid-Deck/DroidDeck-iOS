#include <windows.h>

void entry(void) {
    char input[256], output[256];
    DWORD count = 0, written;
    if (!ReadFile(GetStdHandle(STD_INPUT_HANDLE), input, sizeof input, &count, NULL))
        ExitProcess(1);
    for (DWORD i = 0; i < count; ++i)
        output[count - 1 - i] = input[i];
    if (!WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), output, count, &written, NULL))
        ExitProcess(2);
    ExitProcess(0);
}
