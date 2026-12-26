__declspec(dllimport) unsigned RtlComputeCrc32(unsigned initial, const void *bytes, unsigned count);
__declspec(dllimport) void RtlFillMemory(void *bytes, unsigned long long count, unsigned char value);

static volatile unsigned long long data[2];

#ifdef WINE_HEAP
__declspec(dllimport) void *RtlCreateHeap(unsigned, void *, unsigned long long, unsigned long long, void *, void *);
__declspec(dllimport) void *RtlAllocateHeap(void *, unsigned, unsigned long long);
__declspec(dllimport) unsigned char RtlFreeHeap(void *, unsigned, void *);
__declspec(dllimport) void *RtlDestroyHeap(void *);

__declspec(noinline) static unsigned checksum(const void *bytes) {
    return RtlComputeCrc32(0, bytes, 9);
}
#else
#define checksum(bytes) RtlComputeCrc32(0, bytes, 9)
#endif

unsigned entry(void) {
    data[0] = 0x3837363534333231ULL;
    RtlFillMemory((void *)&data[1], 1, '9');
    unsigned crc = checksum((const void *)data);
    volatile unsigned long long scratch[2];
    scratch[0] = data[0];
    RtlFillMemory((void *)&scratch[1], 1, '9');
    unsigned check = checksum((const void *)scratch);
    unsigned result = (crc ^ 0xcbf43926u) | (check ^ 0xcbf43926u) |
                      ((unsigned)data[1] ^ '9') | ((unsigned)scratch[1] ^ '9');
#ifdef WINE_HEAP
    void *heap = RtlCreateHeap(2, 0, 0, 0, 0, 0);
    volatile unsigned long long *first = RtlAllocateHeap(heap, 8, 128);
    volatile unsigned long long *second = RtlAllocateHeap(heap, 8, 8192);
    first[2] = scratch[0];
    RtlFillMemory((void *)&first[3], 1, '9');
    second[511] = first[2];
    second[512] = first[3];
    result |= checksum((const void *)&second[511]) ^ 0xcbf43926u;
    result |= RtlFreeHeap(heap, 0, (void *)first) ^ 1;
    result |= RtlFreeHeap(heap, 0, (void *)second) ^ 1;
    result |= (unsigned)(unsigned long long)RtlDestroyHeap(heap);
#endif
    return result;
}
