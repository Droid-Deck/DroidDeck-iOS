"""objcfn.py <library> <hex start> <instructions>: disassembly with Objective-C message names and class names filled in."""
import re, struct, subprocess, sys
from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM
path, a, n = sys.argv[1], int(sys.argv[2], 16), int(sys.argv[3])
d = open(path, "rb").read()
md = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
o = subprocess.run(["C:/Program Files/LLVM/bin/llvm-objdump.exe", "--macho", "--bind", path], capture_output=True, text=True).stdout
binds = {int(l.split()[2], 16) & 0xFFFFFFF: l.split()[-1] for l in o.splitlines() if l.startswith("__")}
def text(p):
    p &= 0xFFFFFFFFF
    s = d[p:p + 120].split(b"\0")[0] if 0 < p < len(d) else b""
    return s.decode("latin1") if len(s) > 1 and all(31 < c < 127 for c in s) else ""
def stub(t):
    r = {}
    for i in md.disasm(d[t:t + 16], t):
        q = [x.strip() for x in i.op_str.replace("[", "").replace("]", "").split(",")]
        if i.mnemonic == "adrp": r[q[0]] = int(q[1][1:], 0)
        elif i.mnemonic == "ldr" and len(q) == 3 and q[1] in r:
            p = r[q[1]] + int(q[2][1:], 0)
            if q[0] == "x1": return "[" + text(struct.unpack_from("<Q", d, p)[0]) + "]"
            return binds.get(p, "")
    return ""
r = {}
for i in md.disasm(d[a:a + n * 4], a):
    q = [x.strip() for x in i.op_str.replace("[", "").replace("]", "").split(",")]
    note = ""
    if i.mnemonic == "bl": note = stub(int(q[0][1:], 0))
    elif i.mnemonic == "adrp": r[q[0]] = int(q[1][1:], 0)
    elif i.mnemonic in ("add", "ldr") and len(q) == 3 and q[1] in r and q[2][0] == "#":
        p = r[q[1]] + int(q[2][1:], 0)
        note = binds.get(p, "") or text(p) or (text(struct.unpack_from("<Q", d, p)[0]) if p + 8 < len(d) else "")
    print("%x %-6s %-34s %s" % (i.address, i.mnemonic, i.op_str, note))
