"""whereis.py <dylib> <pc> <return address>...: names of the functions in a crash, when the load address is not known. The file's text must start at 0."""
import bisect, struct, subprocess, sys
NM = r"C:\Program Files\LLVM\bin\llvm-nm.exe"
d = open(sys.argv[1], "rb").read()
pc, *back = [int(x, 16) for x in sys.argv[2:]]
syms = []
for l in subprocess.run([NM, "-n", sys.argv[1]], capture_output=True, text=True).stdout.splitlines():
    p = l.split()
    if len(p) == 3 and p[1] in "tT":
        syms.append((int(p[0], 16), p[2]))
at = [a for a, _ in syms]
def call(o):
    if not 0 <= o < at[-1] + 0x10000:
        return False
    w = struct.unpack_from("<I", d, o)[0]
    return w >> 26 == 0x25 or w & 0xFFFFFC1F == 0xD63F0000
for base in range(max(back + [pc]) - at[-1] & ~0x3FFF, min(back + [pc]) & ~0x3FFF, 0x4000) if back else [0]:
    if all(call(b - 4 - base) for b in back):
        print("load address %x" % base)
        for x in [pc] + back:
            i = bisect.bisect_right(at, x - base) - 1
            print("  %x  %s + 0x%x" % (x - base, syms[i][1], x - base - syms[i][0]))
