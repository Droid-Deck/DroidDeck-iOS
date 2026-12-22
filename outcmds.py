"""outcmds.py <mach-o>: command numbers of the messages chromehtml builds (CHTMLProtoBufMsg<T> vtable next to a constant)"""
import re, sys
sys.path.insert(0, "C:/Users/kurt/ios-tools")
import lief
from macport import thin
raw = bytes(thin(open(sys.argv[1], "rb").read()))
b = lief.MachO.parse(list(raw))[0]
asm = open(sys.argv[2]).read().splitlines()
ptr = {}
for r in b.bindings: pass
def u64(o): return int.from_bytes(raw[o:o+8], "little")
strs = {m.start(): m.group(1).decode() for m in re.finditer(rb"(16CHTMLProtoBufMsgI[0-9]+(C[A-Za-z0-9]+)E)", raw)}
base = b.imagebase
data = [s for s in b.sections if s.name in ("__const", "__data") and "DATA" in s.segment_name]
def rebase(v): return v & 0xFFFFFFFFF
typeinfo = {}
for s in data:
    for o in range(s.offset, s.offset + s.size - 8, 8):
        v = rebase(u64(o))
        try: f = b.virtual_address_to_offset((v & 0x7FFFFFFFFF) if v >= base else v + base)
        except Exception: continue
        if f in strs: typeinfo[s.virtual_address + o - s.offset - 8] = strs[f]
vt = {}
for s in data:
    for o in range(s.offset, s.offset + s.size - 8, 8):
        v = rebase(u64(o))
        for k in (v, v + base):
            if k in typeinfo: vt[s.virtual_address + o - s.offset + 8] = re.search(r"I[0-9]+(C.*)E$", typeinfo[k]).group(1)
print(len(strs), len(typeinfo), len(vt), "message classes")
page = {}
out = {}
for i, l in enumerate(asm):
    m = re.search(r"adrp\s+(x\d+), .*; (0x[0-9a-f]+)", l)
    if m: page[m.group(1)] = int(m.group(2), 16); continue
    m = re.search(r"add\s+(x\d+), (x\d+), #(\d+)", l)
    if m and m.group(2) in page:
        a = page[m.group(2)] + int(m.group(3))
        if a in vt:
            near = asm[max(0, i - 14):i + 14]
            nums = [int(x) for n in near for x in re.findall(r"mov\s+w\d+, #(\d+)", n) if int(x) < 260]
            out.setdefault(vt[a], []).append(nums)
for k in sorted(out): print(k, out[k][:4])
