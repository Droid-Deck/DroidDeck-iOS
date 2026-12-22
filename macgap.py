"""macgap.py <mach-o...>: imported symbols of the arm64 slice that no iOS SDK library exports.
The SDK index comes from macos-on-ios-public/tools/gap.py (MIT); the Mach-O reading uses lief because this runs on Windows."""
import pickle
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

import lief

HERE = Path(__file__).resolve().parent
SDK = HERE / "src/sdks/iPhoneOS16.5.sdk"
CACHE = HERE / "ios_exports.pickle"
lief.logging.disable()


def ios_exports():
    if CACHE.exists():
        return pickle.loads(CACHE.read_bytes())
    subprocess.check_output = lambda *a, **k: str(SDK)
    sys.path.insert(0, str(HERE / "src/macos-on-ios-public/tools"))
    import gap
    result = gap.ios_exports()
    CACHE.write_bytes(pickle.dumps(result))
    return result


KEEP = []


def arm64(path):
    fat = lief.MachO.parse(str(path))
    KEEP.append(fat)
    return next(b for b in fat if "ARM64" in str(b.header.cpu_type))


if __name__ == "__main__":
    symbols, names = ios_exports()
    verbose = "-v" in sys.argv
    ours = set()
    files = [a for a in sys.argv[1:] if a != "-v"]
    for f in files:
        ours |= {s.name for s in arm64(f).exported_symbols}
    for f in files:
        b = arm64(f)
        missing = defaultdict(list)
        total = 0
        for binding in b.bindings:
            if not binding.has_symbol:
                continue
            total += 1
            name = binding.symbol.name
            lib = binding.library.name.split("/")[-1] if binding.has_library else "?"
            if name not in symbols and name not in ours and name not in missing[lib]:
                missing[lib].append(name)
        count = sum(len(v) for v in missing.values())
        print("== %s: %d bindings, %d symbols missing on iOS" % (Path(f).name, total, count))
        for lib, items in sorted(missing.items(), key=lambda kv: -len(kv[1])):
            if items:
                print("  [%s] %d: %s" % (lib, len(items), " ".join(sorted(items) if verbose else sorted(items)[:14])))
