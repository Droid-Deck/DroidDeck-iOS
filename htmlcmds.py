"""htmlcmds.py <mach-o>: web helper command numbers, read from the jump tables whose cases mention HTML_MSG_FUNC names"""
import re
import struct
import sys

sys.path.insert(0, "C:/Users/kurt/ios-tools")
import capstone
import lief
from macport import thin

raw = bytes(thin(open(sys.argv[1], "rb").read()))
b = lief.MachO.parse(list(raw))[0]
text = b.get_section("__text")
base, size, off = text.virtual_address, text.size, text.offset
code = raw[off:off + size]
IMAGE = b.imagebase


def at(va):
    return b.virtual_address_to_offset(va)


def string(va):
    try:
        o = at(va)
        return raw[o:raw.index(b"\0", o)].decode("latin1")
    except Exception:
        return ""


md = capstone.Cs(capstone.CS_ARCH_ARM64, capstone.CS_MODE_ARM)
md.skipdata = True
words = struct.unpack("<%dI" % (len(code) // 4), code[:len(code) // 4 * 4])


def adrp(w, pc):
    if w & 0x9F000000 != 0x90000000:
        return None
    imm = ((w >> 5 & 0x7FFFF) << 2 | w >> 29 & 3)
    if imm & 1 << 20:
        imm -= 1 << 21
    return (pc & ~0xFFF) + (imm << 12)


names = {}
for i, w in enumerate(words[:-1]):
    page = adrp(w, base + i * 4)
    if page is None:
        continue
    rd = w & 31
    for k in range(1, 6):
        if i + k >= len(words):
            break
        n = words[i + k]
        if n & 0xFFC00000 == 0x91000000 and n >> 5 & 31 == rd:
            s = string(page + (n >> 10 & 0xFFF))
            if s.startswith("HTML_MSG_FUNC"):
                names[base + i * 4] = s.split("_", 3)[-1]
            break
print(len(names), "cases")

found = {}
for i, w in enumerate(words):
    if w & 0xFFFFFC1F != 0xD61F0000:
        continue
    window = list(md.disasm(code[max(0, i - 14) * 4:(i + 1) * 4], base + max(0, i - 14) * 4))
    regs, table, bias, limit, load, anchor = {}, None, 0, None, None, None
    for ins in window:
        ops = ins.op_str.split(", ")
        if ins.mnemonic in ("adrp", "adr"):
            regs[ops[0]] = int(ops[1].lstrip("#"), 16)
        elif ins.mnemonic == "add" and len(ops) == 3 and ops[1] in regs and ops[2].startswith("#"):
            regs[ops[0]] = regs[ops[1]] + int(ops[2][1:], 0)
        elif ins.mnemonic == "sub" and len(ops) == 3 and ops[2].startswith("#") and ops[0][0] == "w":
            bias = int(ops[2][1:], 0)
        elif ins.mnemonic == "cmp" and ops[1].startswith("#"):
            limit = int(ops[1][1:], 0)
        elif ins.mnemonic in ("ldrh", "ldrb", "ldrsw", "ldr") and "[" in ins.op_str:
            m = re.search(r"\[(x\d+), (\w+)", ins.op_str)
            if m and m.group(1) in regs:
                table, load = regs[m.group(1)], ins.mnemonic
    if table is None or limit is None or limit > 400:
        continue
    anchors = [v for v in regs.values() if base <= v < base + size]
    size_of = {"ldrh": 2, "ldrb": 1, "ldrsw": 4, "ldr": 4}[load]
    o = at(table)
    for c in range(limit + 1):
        v = int.from_bytes(raw[o + c * size_of:o + (c + 1) * size_of], "little", signed=size_of == 4)
        target = table + v if size_of == 4 else (anchors[-1] if anchors else base + i * 4 + 4) + v * 4
        near = [a for a in names if target <= a < target + 160]
        if near:
            found.setdefault(c + bias, set()).add(names[min(near)])
for c in sorted(found):
    print(c, "/".join(sorted(found[c])))
