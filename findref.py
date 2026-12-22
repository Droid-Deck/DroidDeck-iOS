"""findref.py <library> <hex address>...: adrp+add pairs that produce the address, and data pointers to it."""
import struct, sys
import numpy as np
d = open(sys.argv[1], "rb").read()
want = [int(a, 16) for a in sys.argv[2:]]
w = np.frombuffer(d, dtype="<u4", count=len(d) // 4)
a = np.nonzero((w & 0x9F000000) == 0x90000000)[0]
a = a[a < len(w) - 6]
imm = (((w[a] >> 5) & 0x7FFFF).astype(np.int64) << 2) | ((w[a] >> 29) & 3)
imm[imm >= 1 << 20] -= 1 << 21
page = ((a.astype(np.int64) * 4) & ~0xFFF) + (imm << 12)
for t in want:
    for i in a[page == (t & ~0xFFF)]:
        for j in range(1, 6):
            x = int(w[i + j])
            if (x & 0xFFC00000) == 0x91000000 and (x >> 10) & 0xFFF == t & 0xFFF and (x >> 5) & 31 == int(w[i]) & 31:
                print("%x: code at %x" % (t, i * 4))
    q = np.frombuffer(d, dtype="<u8", count=len(d) // 8)
    for i in np.nonzero((q & 0xFFFFFFFFF) == t)[0][:8]:
        print("%x: data at %x" % (t, i * 8))
