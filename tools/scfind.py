"""scfind.py <library> flag <hex offset> | text <string> | words <part>: finds code in a Mac library that uses a field, a string, or lists strings."""
import re
import struct
import sys

d = open(sys.argv[1], "rb").read()
if d[:4] == b"\xca\xfe\xba\xbe":
    for i in range(struct.unpack(">I", d[4:8])[0]):
        cpu, _, off, size, _ = struct.unpack(">5I", d[8 + 20 * i:28 + 20 * i])
        if cpu == 0x100000C:
            d = d[off:off + size]
            break
q, text = 32, None
for _ in range(struct.unpack("<I", d[16:20])[0]):
    c, s = struct.unpack("<II", d[q:q + 8])
    if c == 0x19:
        for k in range(struct.unpack("<I", d[q + 64:q + 68])[0]):
            b = q + 72 + 80 * k
            if d[b:b + 16].strip(b"\0") == b"__text":
                text = struct.unpack("<QQI", d[b + 32:b + 52])
    q += s
base, size, off = text
W = struct.unpack("<%dI" % (size // 4), d[off:off + size // 4 * 4])


def uses(a):
    page = a & ~0xFFF
    for i, w in enumerate(W):
        if w & 0x9F000000 == 0x90000000:
            im = (w >> 5 & 0x7FFFF) << 2 | (w >> 29 & 3)
            im -= (im & 0x100000) << 1
            if ((base + 4 * i) & ~0xFFF) + im * 0x1000 == page:
                for x in W[i + 1:i + 5]:
                    if x & 0xFF800000 == 0x91000000 and (x >> 5 & 31) == (w & 31) and page + (x >> 10 & 0xFFF) == a:
                        yield base + 4 * i


if sys.argv[2] == "flag":
    f = int(sys.argv[3], 16)
    for i, w in enumerate(W):
        if w & 0xFFC00000 in (0x39000000, 0x39400000) and w >> 10 & 0xFFF == f:
            print("%s w%d, [x%d, #%x] at %x" % ("strb" if w & 0x400000 == 0 else "ldrb", w & 31, w >> 5 & 31, f, base + 4 * i))
elif sys.argv[2] == "text":
    for m in re.finditer(re.escape(sys.argv[3].encode()), d):
        a = d.rfind(b"\0", 0, m.start()) + 1
        print("%x %r used at %s" % (a, d[a:a + 100].split(b"\0")[0], [hex(x) for x in uses(a)][:8]))
else:
    for m in re.finditer(rb"[\x20-\x7e]*" + re.escape(sys.argv[3].encode()) + rb"[\x20-\x7e]*", d):
        print("%x %s" % (m.start(), m.group()[:160].decode()))
