import re
import numpy as np
from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM
R = "C:/Users/kurt/ios-tools/"
d = open(R + "macprobe/conv-cef/libcef.dylib", "rb").read()
w = np.frombuffer(d, dtype="<u4", count=len(d) // 4)
md = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
def names(f, t):
    s = open(R + "cef-src/cef-6478/include/capi/" + f).read()
    s = s.split("} " + t + ";")[0].rsplit("typedef struct", 1)[1]
    return re.findall(r"\(CEF_CALLBACK\* (\w+)\)\s*\((.*?)\);", s, re.S)
hits = [int(x) for x in np.nonzero((w & 0xFFFF83FF) == 0xA9018000)[0]] + [int(x) for x in np.nonzero((w & 0xFFFF83FF) == 0xF9001000)[0]]
found = {}
for h in [int(x) for x in np.nonzero((w & 0xFFFF83FF) == 0xA9018000)[0]]:
    a = h * 4 - 24
    regs, slots = {}, {}
    for i in md.disasm(d[a:a + 2600], a):
        o = [x.strip() for x in i.op_str.replace("[", "").replace("]", "").split(",")]
        try:
            if i.mnemonic == "mov" and o[1][0] == "#": regs[o[0].replace("w", "x")] = int(o[1][1:], 0)
            elif i.mnemonic in ("adrp", "adr"): regs[o[0]] = int(o[1][1:], 0)
            elif i.mnemonic == "add" and o[2][0] == "#": regs[o[0]] = regs.get(o[1], 0) + int(o[2][1:], 0)
            elif i.mnemonic == "stp" and o[2] == "x0": n = int(o[3][1:], 0); slots[n] = regs.get(o[0]); slots[n + 8] = regs.get(o[1])
            elif i.mnemonic == "str" and o[1] == "x0": slots[int(o[2][1:], 0)] = regs.get(o[0])
            elif i.mnemonic in ("ret", "b") and i.address > h * 4: break
        except (ValueError, IndexError): pass
    z = slots.get(0x20)
    if z and 0x28 < z < 0x600 and z % 8 == 0 and slots.get(0x48): found[h * 4] = (z, [slots.get(0x48 + k) or 0 for k in range(0, z - 40, 8)])
print({hex(k): hex(v[0]) for k, v in found.items() if v[0] >= 0xD0})
def show(f, t, table):
    n = names(f, t)
    for k, a in enumerate(table):
        e = []
        for i in md.disasm(d[a:a + 240], a):
            if i.mnemonic == "ret": break
            if i.mnemonic in ("ldr", "fmov", "mov", "cbz", "ucvtf", "add", "blr") and i.address > a + 24 and not (i.mnemonic == "ldr" and "0x" not in i.op_str): e.append(i.mnemonic + " " + i.op_str)
        print(k, hex(a), n[k][0] + "(" + str(n[k][1].count(",")) + ")" if k < len(n) else "EXTRA", "|", "; ".join(e[:11]))
for k, (z, t) in found.items():
    if z == 0xF0 and hex(k) == "0x29baa4": show("cef_browser_capi.h", "cef_browser_t", t)
    if hex(k) == "0x29c49c": show("cef_browser_capi.h", "cef_browser_host_t", t)
