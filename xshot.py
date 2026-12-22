"""xshot.py <in.xwd> <out.png>: convert a 24 or 32 bits-per-pixel XWD dump to PNG"""
import struct, sys
from PIL import Image
d = open(sys.argv[1], "rb").read()
h = struct.unpack(">25I", d[:100])
size, w, hgt, bpp, stride, ncol = h[0], h[4], h[5], h[11], h[12], h[19]
Image.frombuffer("RGB", (w, hgt), d[size + ncol * 12:], "raw", "BGR" if bpp == 24 else "BGRX", stride, 1).save(sys.argv[2])
print(w, hgt, bpp)
