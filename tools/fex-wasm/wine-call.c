__declspec(dllimport) unsigned RtlComputeCrc32(unsigned initial, const void *bytes, unsigned count);
__declspec(dllimport) void RtlFillMemory(void *bytes, unsigned long long count, unsigned char value);

static volatile unsigned long long data[2];

unsigned entry(void) {
    data[0] = 0x3837363534333231ULL;
    RtlFillMemory((void *)&data[1], 1, '9');
    unsigned crc = RtlComputeCrc32(0, (const void *)data, 9);
    volatile unsigned long long scratch[2];
    scratch[0] = data[0];
    RtlFillMemory((void *)&scratch[1], 1, '9');
    unsigned check = RtlComputeCrc32(0, (const void *)scratch, 9);
    return (crc ^ 0xcbf43926u) | (check ^ 0xcbf43926u) |
           ((unsigned)data[1] ^ '9') | ((unsigned)scratch[1] ^ '9');
}
