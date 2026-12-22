"""wireids.py <mach-o>: web helper message numbers, by the message class each case of the dispatch switch handles.

chromehtml.dylib receives what the helper sends, "Steam Helper" receives what Steam sends: both together give every number.
"""
import re
import struct
import sys

sys.path.insert(0, "C:/Users/kurt/ios-tools")
import lief
from macport import thin


def signed(v, bits):
    return v - (1 << bits) if v >> (bits - 1) & 1 else v


class Image:
    def __init__(self, path):
        self.raw = bytes(thin(open(path, "rb").read()))
        self.b = lief.MachO.parse(list(self.raw))[0]
        t = self.b.get_section("__text")
        self.base, self.end = t.virtual_address, t.virtual_address + t.size
        self.words = struct.unpack_from("<%dI" % (t.size // 4), self.raw, t.offset)
        self.segs = [(s.virtual_address, s.virtual_address + s.file_size, s.file_offset) for s in self.b.segments]
        self.starts = self._starts()
        self.refs = self._refs()

    def off(self, va):
        for lo, hi, o in self.segs:
            if lo <= va < hi:
                return va - lo + o
        return None

    def word(self, va):
        return self.words[(va - self.base) // 4] if self.base <= va < self.end else 0

    def string(self, va):
        o = self.off(va)
        if o is None:
            return ""
        return self.raw[o:self.raw.index(b"\0", o)].decode("latin1")

    def _starts(self):
        """function starts, from LC_FUNCTION_STARTS"""
        cmd = next(c for c in self.b.commands if type(c).__name__ == "FunctionStarts")
        return sorted(self.b.imagebase + f for f in cmd.functions)

    def function(self, va):
        import bisect
        i = bisect.bisect_right(self.starts, va)
        return self.starts[i - 1], self.starts[i] if i < len(self.starts) else self.end

    def _refs(self):
        """{instruction address: address it forms with adrp + add}"""
        out, page = {}, {}
        for i, w in enumerate(self.words):
            pc = self.base + i * 4
            if w & 0x9F000000 == 0x90000000:
                imm = signed((w >> 5 & 0x7FFFF) << 2 | w >> 29 & 3, 21)
                page[w & 31] = ((pc & ~0xFFF) + (imm << 12), i)
            elif w & 0xFF800000 == 0x91000000:
                got = page.get(w >> 5 & 31)
                if got and i - got[1] < 24:
                    out[pc] = got[0] + ((w >> 10 & 0xFFF) << (12 if w >> 22 & 1 else 0))
            elif w & 0x9F000000 == 0x10000000:
                out[pc] = pc + signed((w >> 5 & 0x7FFFF) << 2 | w >> 29 & 3, 21)
        return out

    def vtables(self, pattern):
        """{address a constructor stores: class name} for classes whose type name matches"""
        names = {}
        for m in re.finditer(pattern, self.raw):
            names[m.start()] = m
        info, out = {}, {}
        slots = []
        for s in self.b.sections:
            if "DATA" not in s.segment_name or s.name not in ("__const", "__data"):
                continue
            for o in range(s.offset, s.offset + s.size - 7, 8):
                v = struct.unpack_from("<Q", self.raw, o)[0]
                if v:
                    slots.append((s.virtual_address + o - s.offset, v & 0xFFFFFFFFF, v & 0x7FFFFFFFFFF))
        base = self.b.imagebase

        def places(low, wide):
            return {low, low + base, wide}
        for va, low, wide in slots:
            for v in places(low, wide):
                o = self.off(v)
                if o in names:
                    info[va - 8] = names[o]
        for va, low, wide in slots:
            for v in places(low, wide):
                if v in info:
                    out[va + 8] = info[v]
        return out

    def switches(self):
        """(address, {case: target}) of every jump table"""
        for i, w in enumerate(self.words):
            if w & 0xFFFFFC1F != 0xD61F0000:
                continue
            table = scale = limit = None
            bias, anchor = 0, None
            for k in range(max(0, i - 16), i):
                x, pc = self.words[k], self.base + k * 4
                if pc in self.refs:
                    a = self.refs[pc]
                    if self.base <= a < self.end and x & 0x9F000000 == 0x10000000:
                        anchor = a
                    else:
                        table = a
                elif x & 0xFF80001F == 0x7100001F:
                    limit = x >> 10 & 0xFFF
                elif x & 0xFF800000 == 0x51000000:
                    bias = x >> 10 & 0xFFF
                elif x & 0xFFE00C00 == 0xB8A00800:
                    scale = 4
                elif x & 0xFFE00C00 == 0x78600800:
                    scale = 2
                elif x & 0xFFE00C00 == 0x38600800:
                    scale = 1
            if table is None or limit is None or scale is None or self.off(table) is None:
                continue
            o, cases = self.off(table), {}
            for c in range(limit + 1):
                v = int.from_bytes(self.raw[o + c * scale:o + (c + 1) * scale], "little", signed=scale == 4)
                cases[c + bias] = table + v if scale == 4 else (anchor or self.base + i * 4 + 4) + v * 4
            yield self.base + i * 4, cases


MESSAGE = rb"16CHTMLProtoBufMsgI\d+CMsg([A-Za-z0-9_]+?)E(?=\0)"


def numbers(image):
    """{message name: number} from the largest switch over messages"""
    vt = image.vtables(MESSAGE)

    def classes(at, stop, deep):
        """message classes used by straight code from `at`, following calls one level down"""
        seen, pc = [], at
        while pc < stop:
            w = image.word(pc)
            if image.refs.get(pc) in vt:
                seen.append(vt[image.refs[pc]].group(1).decode())
            elif w >> 26 in (0x25, 0x05):
                to = pc + signed(w & 0x3FFFFFF, 26) * 4
                if deep and image.base <= to < image.end:
                    lo, hi = image.function(to)
                    if to == lo:
                        seen += classes(lo, min(hi, lo + 1600), False)
                if w >> 26 == 0x05:
                    break
            elif w == 0xD65F03C0:
                break
            if seen:
                break
            pc += 4
        return seen
    best = {}
    for at, cases in image.switches():
        if len(cases) < 20:
            continue
        usual = max(set(cases.values()), key=list(cases.values()).count)
        _, stop = image.function(at)
        got = {}
        for n, target in cases.items():
            if target != usual and image.base <= target < image.end:
                for name in classes(target, stop, True)[:1]:
                    got.setdefault(name, []).append(n)
        if len(got) > len(best):
            best = got
    return best


if __name__ == "__main__":
    im = Image(sys.argv[1])
    found = numbers(im)
    print(len(found), "messages")
    print(" ".join("%s=%s" % (k, "/".join(map(str, v))) for k, v in sorted(found.items(), key=lambda x: x[1])))
