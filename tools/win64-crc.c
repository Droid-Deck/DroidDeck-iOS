#include <windows.h>

void entry(void) {
    char input[256], line[] = "CRC32 00000000\r\n";
    DWORD count = 0, written;
    if (!ReadFile(GetStdHandle(STD_INPUT_HANDLE), input, sizeof input, &count, NULL))
        ExitProcess(1);
    DWORD crc = ~0u;
    for (DWORD i = 0; i < count; i++) {
        crc ^= (unsigned char)input[i];
        for (int bit = 0; bit < 8; bit++)
            crc = (crc >> 1) ^ (0xedb88320u & -(crc & 1));
    }
    crc = ~crc;
    for (int i = 13; i >= 6; i--) {
        line[i] = "0123456789ABCDEF"[crc & 15];
        crc >>= 4;
    }
    if (!WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), line, sizeof line - 1, &written, NULL))
        ExitProcess(2);
    ExitProcess(0);
}
