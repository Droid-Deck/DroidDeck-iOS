"""tables.py <library>: every CEF C table the library fills in (size, constructor, functions in order)."""
import sys, struct
import numpy as np
from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM
d = open(sys.argv[1], "rb").read()
w = np.frombuffer(d, dtype="<u4", count=len(d) // 4)
only = [int(x, 16) for x in sys.argv[2:]]
# stp x0, x?, [x0, #0x18]: the constructor stores its own address and the table's size
hits = np.nonzero((w & 0xFFFF83FF) == 0xA9018000)[0]
md = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
for h in hits:
    a = int(h) * 4 - 60
    regs, slots, size, seen = {}, {}, None, False
    for i in md.disasm(d[a:a + 2400], a):
        o = [x.strip() for x in i.op_str.replace("[", "").replace("]", "").split(",")]
        try:
            if i.mnemonic == "mov" and o[1].startswith("#"): regs[o[0].replace("w", "x")] = int(o[1][1:], 0)
            elif i.mnemonic == "adrp": regs[o[0]] = int(o[1][1:], 0)
            elif i.mnemonic == "add" and o[2].startswith("#"): regs[o[0]] = regs.get(o[1], 0) + int(o[2][1:], 0)
            elif i.mnemonic == "stp" and o[2] == "x0" and len(o) == 4:
                n = int(o[3][1:], 0); slots[n] = regs.get(o[0]); slots[n + 8] = regs.get(o[1])
            elif i.mnemonic in ("str", "stur") and o[1] == "x0" and len(o) == 3 and o[0][0] == "x": slots[int(o[2][1:], 0)] = regs.get(o[0])
            elif i.mnemonic in ("ret", "b") and i.address > h * 4: break
        except (ValueError, IndexError): pass
    size = slots.get(0x20)
    if not size or size > 0x800 or size % 8: continue
    f = [slots.get(0x48 + k) for k in range(0, size - 40, 8)]
    if None in f or min(f, default=0) < 0x1000: continue
    if only and size not in only: continue
    print("%x size %x (%d):" % (h * 4, size, len(f)), " ".join("%x" % x for x in f) if only else "")
