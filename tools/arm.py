"""arm.py <library> <hex offset> [before] [after]: instantly disassembles around an offset, naming strings and imported functions."""
import mmap
import pickle
import struct
import sys
from pathlib import Path

import capstone

path = Path(sys.argv[1])
at = int(sys.argv[2], 16)
before, after = (int(x) for x in (sys.argv[3:5] + ["160", "24"][len(sys.argv) - 3:])[:2])
before &= ~3
held = open(path, "rb")
d = mmap.mmap(held.fileno(), 0, access=mmap.ACCESS_READ)


def stubs():
    cache = path.with_suffix(".stubs")
    if cache.exists() and cache.stat().st_mtime > path.stat().st_mtime:
        return pickle.loads(cache.read_bytes())
    n, off, secs, sym, ind = struct.unpack_from("<I", d, 16)[0], 32, [], None, None
    for _ in range(n):
        cmd, size = struct.unpack_from("<2I", d, off)
        if cmd == 0x19:
            for i in range(struct.unpack_from("<I", d, off + 64)[0]):
                s = off + 72 + i * 80
                addr, length, foff = struct.unpack_from("<QQI", d, s + 32)
                flags, r1, r2 = struct.unpack_from("<3I", d, s + 64)
                secs.append((addr, length, flags & 255, r1, r2))
        elif cmd == 2:
            sym = struct.unpack_from("<4I", d, off + 8)
        elif cmd == 0xB:
            ind = struct.unpack_from("<2I", d, off + 56)
        off += size
    names = {}
    for addr, length, kind, r1, r2 in secs:
        if kind not in (6, 7, 8):
            continue
        step = r2 if kind == 8 else 8
        for i in range(length // step):
            k = struct.unpack_from("<I", d, ind[0] + 4 * (r1 + i))[0]
            if k & 0xC0000000:
                continue
            p = sym[2] + struct.unpack_from("<I", d, sym[0] + 16 * k)[0]
            names[addr + i * step] = d[p:d.find(b"\0", p)].decode()
    cache.write_bytes(pickle.dumps(names))
    return names


names = stubs()
md = capstone.Cs(capstone.CS_ARCH_ARM64, capstone.CS_MODE_ARM)
md.skipdata = True
page = {}
for i in md.disasm(d[at - before:at + after], at - before):
    note, ops = "", i.op_str.replace("#", "").split(", ")
    try:
        if i.mnemonic == "adrp":
            page[ops[0]] = int(ops[1], 16)
        elif i.mnemonic in ("add", "ldr") and len(ops) > 1:
            base, imm = (ops[1], ops[2]) if i.mnemonic == "add" else (ops[1].strip("[]"), ops[2].strip("[]") if len(ops) > 2 else "0")
            if base in page:
                t = page[base] + int(imm, 0)
                s = d[t:t + 90].split(b"\0")[0]
                if ops[0] in ("x1", "x0") and i.mnemonic == "ldr" and t + 8 <= len(d):
                    q = struct.unpack_from("<Q", d, t)[0] & 0xFFFFFFFFF
                    s = d[q:q + 90].split(b"\0")[0] if 0 < q < len(d) else b""
                    t = q if len(s) > 1 else t
                note = names.get(t) or (repr(s.decode()) if len(s) > 2 and all(31 < c < 127 or c in (9, 10) for c in s) else hex(t))
        elif i.mnemonic in ("bl", "b"):
            note = names.get(int(ops[0], 16), "")
    except (ValueError, IndexError):
        pass
    print("%s%8x  %-7s %s%s" % (">" if i.address == at else " ", i.address, i.mnemonic, i.op_str, "   ; " + note if note else ""))
