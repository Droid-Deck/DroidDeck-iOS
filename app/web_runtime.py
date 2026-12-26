"""Read an unmodified Boxedwine Web release or its extracted www directory."""
import hashlib
import re
import sys
import zipfile
from pathlib import Path

FILES = ("boxedwine.html", "boxedwine.css", "boxedwine-shell.js", "boxedwine.js", "boxedwine.wasm", "fsfs.js")


def select(names, read):
    roots = [n[:-len("st-jit/boxedwine.html")] for n in names
             if n == "st-jit/boxedwine.html" or n.endswith("/www/st-jit/boxedwine.html")]
    if len(roots) != 1:
        raise ValueError("Expected one Boxedwine st-jit web runtime")
    root = roots[0]
    wine = [n for n in names if re.fullmatch(re.escape(root) + r"data/TinyCore[^/]*Wine[^/]*-web[.]zip", n)]
    if len(wine) != 1:
        raise ValueError("Expected one TinyCore Wine web image")
    files = {name: read(root + "st-jit/" + name) for name in FILES}
    files["wine.zip"] = read(wine[0])
    checks = {
        "boxedwine.html": (b"id=canvas",),
        "boxedwine.js": (b"var FS=", b"FS.write("),
        "boxedwine-shell.js": (b"rootfs", b"IDBFS"),
        "boxedwine.wasm": (bytes.fromhex("0061736d01000000"),),
    }
    for name, markers in checks.items():
        for marker in markers:
            if marker not in files[name]:
                raise ValueError(f"Review WebGame integration: {name} lacks {marker!r}")
    if not any(b"Showing Window" in files[name] for name in FILES):
        raise ValueError("Review WebGame startup signal")
    return files


def runtime(source):
    path = Path(source)
    if path.is_dir():
        names = [n.relative_to(path).as_posix() for n in path.rglob("*") if n.is_file()]
        return select(names, lambda name: (path / name).read_bytes())
    with zipfile.ZipFile(path) as archive:
        return select(archive.namelist(), archive.read)


if __name__ == "__main__":
    for name, data in runtime(sys.argv[1]).items():
        print(hashlib.sha256(data).hexdigest(), name)
