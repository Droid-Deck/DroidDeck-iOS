"""room.py <symbols from llvm-nm> <in> <out>: tells FEX's part for 32-bit programs which addresses to use. By itself it takes those that Steam's browser has."""
import struct, sys

FROM, TO = 0x7300000000, 0x73BFFFFFFF  # in the room that Windows.m keeps free, above the 4 GB of the program itself
symbols, source, target = sys.argv[1:]
at = {p[2]: int(p[0], 16) for p in (line.split() for line in open(symbols)) if len(p) == 3}
d = bytearray(open(source, "rb").read())
pe = struct.unpack_from("<I", d, 0x3C)[0]
count, optional = struct.unpack_from("<H", d, pe + 6)[0], struct.unpack_from("<H", d, pe + 20)[0]
base, align = struct.unpack_from("<Q", d, pe + 24 + 24)[0], struct.unpack_from("<I", d, pe + 24 + 36)[0]
first = at["ios_fex_band_base"] - base
for header in (pe + 24 + optional + 40 * i + 8 for i in range(count)):
    size, start, raw_size, raw = struct.unpack_from("<4I", d, header)
    if start <= first < start + size:
        break
else:
    sys.exit("ios_fex_band_base is in no section")
# The file leaves out the end of this section, which is all zeros. Now all of it is there, behind the rest.
data = bytearray(d[raw:raw + min(raw_size, size)].ljust(size, b"\0"))
for name, value in (("ios_fex_band_base", FROM), ("ios_fex_band_end", TO)):
    struct.pack_into("<Q", data, at[name] - base - start, value)
d += bytes(-len(d) % align)
struct.pack_into("<2I", d, header + 8, (size + align - 1) // align * align, len(d))
d += data + bytes(-size % align)
open(target, "wb").write(d)
