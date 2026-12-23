"""machinfo.py <file...>: architectures, target platform and non-system-library imports of Mach-O files"""
import sys, lief
lief.logging.disable()
for p in sys.argv[1:]:
    fat = lief.MachO.parse(p)
    if fat is None:
        print(p, "not Mach-O"); continue
    print("==", p.split("/")[-1], [str(b.header.cpu_type).split(".")[-1] for b in fat])
    for b in fat:
        if "ARM64" in str(b.header.cpu_type):
            bv = b.build_version
            print("  platform", bv.platform if bv else b.version_min and b.version_min.version, "min", bv.minos if bv else "")
            print("  links", " ".join(l.name.split("/")[-1] for l in b.libraries))
