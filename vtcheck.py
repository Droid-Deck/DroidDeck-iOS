"""vtcheck.py <arm64 dylib> <map class, e.g. 14IClientUserMap> <first name offset hex>: which method name each vtable slot's code uses"""
import struct, sys, re
import lief, capstone
lief.logging.disable()
path, cls = sys.argv[1], sys.argv[2].encode()
want = sys.argv[3:]
raw = open(path, "rb").read()
b = lief.MachO.parse(path)[0]
segs = [(s.name, s.virtual_address, s.file_offset, s.file_size) for s in b.segments if s.file_size]
base = min(v for n, v, f, z in segs)
def va(o): return next(v + o - f for n, v, f, z in segs if f <= o < f + z)
def off(a): return next((f + a - v for n, v, f, z in segs if v <= a < v + z), None)
data = [(v, f, z) for n, v, f, z in segs if n.startswith("__DATA")]
def tgt(q): return None if q >> 63 or not q else (q & 0xFFFFFFFFF)
index = {}
for v, f, z in data:
    for i, q in enumerate(struct.unpack_from("<%dQ" % (z // 8), raw, f)):
        t = tgt(q)
        if t: index.setdefault(t, []).append(v + i * 8)
def refs(a): return index.get(a, []) + (index.get(a - base, []) if base else [])
name = raw.find(bytes(1) + cls + bytes(1)) + 1
print("type name", hex(va(name)), "refs", [hex(x) for x in refs(va(name))])
md = capstone.Cs(capstone.CS_ARCH_ARM64, capstone.CS_MODE_ARM)
def strings_in(fn, limit=160):
    o = off(fn); out = []; page = {}
    if o is None: return out
    for ins in md.disasm(raw[o:o + limit * 4], fn):
        if ins.mnemonic == "adrp":
            r, imm = ins.op_str.split(", #"); page[r] = int(imm, 16)
        elif ins.mnemonic == "add" and ins.op_str.count("#") == 1:
            p = ins.op_str.replace("#", "").split(", ")
            if len(p) == 3 and p[1] in page:
                so = off(page[p[1]] + int(p[2], 16))
                if so:
                    e = raw.find(bytes(1), so); s = raw[so:e]
                    if re.fullmatch(rb"[A-Za-z_][A-Za-z0-9_]{3,70}", s): out.append(s.decode())
        elif ins.mnemonic == "ret": break
    return out
for r in refs(va(name)):
    ti = r - 8
    for vt in refs(ti):
        print("typeinfo", hex(ti), "vtable", hex(vt + 8))
        o = off(vt + 8)
        for i in range(70):
            t = tgt(struct.unpack_from("<Q", raw, o + i * 8)[0])
            if not t: print("  slot", i, "empty"); break
            s = strings_in(t + (0 if t >= base else base))
            if i < 8 or not want or any(w in s for w in want): print("  slot %3d %s %s" % (i, hex(t), s[:6]))
