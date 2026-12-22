"""strs.py <mach-o> <out.txt>: printable strings of the arm64 slice, one per line, with file offset"""
import re
import sys

sys.path.insert(0, "C:/Users/kurt/ios-tools")
from macport import thin

d = bytes(thin(open(sys.argv[1], "rb").read()))
with open(sys.argv[2], "w", encoding="utf-8") as o:
    for m in re.finditer(rb"[ -~]{4,}", d):
        o.write("%x %s\n" % (m.start(), m.group().decode()))
