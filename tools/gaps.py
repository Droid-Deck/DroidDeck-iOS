"""gaps.py: functions that Proton's Windows files want from ours (wine/ours.txt) and that ours do not have. A game that gets to one of them ends.
Needs wine/out/dev.zip (wine/make.sh pack dev) and Proton's files/lib/wine. gaps.py <that folder>"""
import struct, sys, zipfile
from pathlib import Path


class Pe:
    def __init__(self, path):
        d = self.d = path.read_bytes()
        pe = struct.unpack_from("<I", d, 0x3C)[0]
        n, opt = struct.unpack_from("<H", d, pe + 6)[0], struct.unpack_from("<H", d, pe + 20)[0]
        self.wide = struct.unpack_from("<H", d, pe + 24)[0] == 0x20B
        self.dirs = pe + 24 + (112 if self.wide else 96)
        self.sections = [struct.unpack_from("<4I", d, pe + 24 + opt + 40 * i + 8) for i in range(n)]

    def at(self, rva):
        for size, start, raw_size, raw in self.sections:
            if start <= rva < start + max(size, raw_size):
                return raw + rva - start
        raise ValueError(hex(rva))

    def text(self, rva):
        o = self.at(rva)
        return self.d[o:self.d.index(b"\0", o)].decode("latin1")

    def dir(self, i):
        return struct.unpack_from("<I", self.d, self.dirs + 8 * i)[0]

    def exports(self):
        if not self.dir(0):
            return set()
        o = self.at(self.dir(0))
        first, funcs, names, _, name_table, ordinals = struct.unpack_from("<6I", self.d, o + 16)
        found = {first + i for i in range(funcs)}
        return found | {self.text(struct.unpack_from("<I", self.d, self.at(name_table) + 4 * i)[0]) for i in range(names)}

    def imports(self):
        for index, step, name_at, table_at in ((1, 20, 12, 0), (13, 32, 4, 16)):  # as it starts, and when first used
            if not self.dir(index):
                continue
            o = self.at(self.dir(index))
            while struct.unpack_from("<I", self.d, o + name_at)[0]:
                table = struct.unpack_from("<I", self.d, o + table_at)[0] or struct.unpack_from("<I", self.d, o + 16)[0]
                t, size = self.at(table), 8 if self.wide else 4
                while v := int.from_bytes(self.d[t:t + size], "little"):
                    yield self.text(struct.unpack_from("<I", self.d, o + name_at)[0]).lower(), v & 0xFFFF if v >> (8 * size - 1) else self.text(v + 2)
                    t += size
                o += step


here = Path(__file__).resolve().parent.parent
pack, proton = zipfile.Path(here / "wine/out/dev.zip"), Path(sys.argv[1])
without = set((pack / "without.txt").read_text().split())
for ours, theirs in (("arm64ec-windows", "aarch64-windows"), ("aarch64-windows", "aarch64-windows"), ("i386-windows", "i386-windows")):
    if not (proton / theirs).exists():
        continue
    have = {p.name: Pe(p).exports() for p in (pack / ours).iterdir()}
    gaps = {}
    for p in sorted((proton / theirs).iterdir()):
        if p.name in have or p.name in without or p.suffix not in (".dll", ".exe", ".drv", ".acm", ".ax", ".cpl", ".ocx"):
            continue
        try:
            for dll, name in Pe(p).imports():
                if dll in have and name not in have[dll]:
                    gaps.setdefault((dll, name), []).append(p.name)
        except (ValueError, struct.error) as e:
            print("   ", p.name, "not read:", e)
    print(ours, len(gaps), "missing")
    for (dll, name), users in sorted(gaps.items(), key=str):
        print("   ", dll, name, "for", ", ".join(users[:6]))
