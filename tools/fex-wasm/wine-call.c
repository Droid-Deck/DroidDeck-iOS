__declspec(dllimport) unsigned RtlComputeCrc32(unsigned initial, const void *bytes, unsigned count);

unsigned entry(void) {
    return RtlComputeCrc32(0, "123456789", 9) ^ 0xcbf43926u;
}
