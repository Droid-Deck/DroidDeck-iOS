"""pack.py <out.ipa> <app-name> <source=path-in-app>...: writes the ipa straight from the source folders, lightly compressed."""
import sys
import zipfile
from pathlib import Path

out, app, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as z:
    for pair in pairs:
        src, dst = pair.split("=")
        src = Path(src)
        for f in sorted(src.rglob("*")) if src.is_dir() else [src]:
            if f.is_file():
                rel = f.relative_to(src).as_posix() if src.is_dir() else ""
                z.write(f, "/".join(p for p in ("Payload", app + ".app", dst, rel) if p))
print(out, Path(out).stat().st_size >> 20, "MB")
