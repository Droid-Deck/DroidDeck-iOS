"""Read an unmodified Boxedwine Web release or its extracted www directory."""
import hashlib
import re
import sys
import zipfile
from pathlib import Path

FILES = ("boxedwine.html", "boxedwine.css", "boxedwine-shell.js", "boxedwine.js", "boxedwine.wasm", "fsfs.js")


def select(names, read, target="st-jit"):
    if target not in ("st", "st-jit", "mt", "mt-jit"):
        raise ValueError("Unknown Boxedwine Web target")
    html = target + "/boxedwine.html"
    roots = [n[:-len(html)] for n in names if n == html or n.endswith("/www/" + html)]
    if len(roots) != 1:
        raise ValueError(f"Expected one Boxedwine {target} web runtime")
    root = roots[0]
    wine = [n for n in names if re.fullmatch(re.escape(root) + r"data/TinyCore[^/]*Wine[^/]*-web[.]zip", n)]
    if len(wine) != 1:
        raise ValueError("Expected one TinyCore Wine web image")
    files = {name: read(root + target + "/" + name) for name in FILES}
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


def runtime(source, target="st-jit"):
    path = Path(source)
    if path.is_dir():
        names = [n.relative_to(path).as_posix() for n in path.rglob("*") if n.is_file()]
        return select(names, lambda name: (path / name).read_bytes(), target)
    with zipfile.ZipFile(path) as archive:
        return select(archive.namelist(), archive.read, target)


if __name__ == "__main__":
    for name, data in runtime(sys.argv[1], *sys.argv[2:]).items():
        print(hashlib.sha256(data).hexdigest(), name)
