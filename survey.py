"""survey.py <mach-o>: which kinds of arm64 instructions a library's code uses, by encoding group."""
import collections, struct, sys
from pathlib import Path
import numpy as np
import macport
d = bytes(macport.thin(Path(sys.argv[1]).read_bytes()))
off, text = 32, []
for _ in range(struct.unpack_from("<I", d, 16)[0]):
    cmd, size = struct.unpack_from("<2I", d, off)
    if cmd == 0x19:
        for s in range(struct.unpack_from("<I", d, off + 64)[0]):
            q = off + 72 + s * 80
            if struct.unpack_from("<I", d, q + 64)[0] & 0x80000400:
                sz, o = struct.unpack_from("<QI", d, q + 40); text.append((o, sz))
    off += size
w = np.concatenate([np.frombuffer(d[o:o + (n & ~3)], dtype="<u4") for o, n in text])
g = (w >> 25) & 15
kind = {8: "int-imm", 9: "int-imm", 10: "branch/sys", 11: "branch/sys", 4: "load/store", 6: "load/store", 12: "load/store", 14: "load/store",
        5: "int-reg", 13: "int-reg", 7: "fp/simd", 15: "fp/simd"}
c = collections.Counter({k: 0 for k in set(kind.values())})
for i, n in zip(*np.unique(g, return_counts=True)): c[kind.get(int(i), "other")] += int(n)
simd = w[(g == 7) | (g == 15)]
forms = np.unique(simd & ~np.uint32(0x001F03FF))
excl = int(((w & 0x3F000000) == 0x08000000).sum()); svc = int(((w & 0xFFE0001F) == 0xD4000001).sum())
print("%-22s %8d instr  %s  simd forms %d  exclusive/ordered %d  svc %d" % (Path(sys.argv[1]).name, len(w), {k: "%.1f%%" % (100 * v / len(w)) for k, v in sorted(c.items())}, len(forms), excl, svc))
