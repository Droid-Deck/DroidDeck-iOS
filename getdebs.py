"""getdebs.py <package...>: download Debian trixie arm64 packages into debs/, checked against the archive's hashes"""
import hashlib
import lzma
import sys
import urllib.request
from pathlib import Path

BASE = "https://deb.debian.org/debian/"
out = Path(__file__).resolve().parent / "debs"
out.mkdir(exist_ok=True)
index = urllib.request.urlopen(BASE + "dists/trixie/main/binary-arm64/Packages.xz", timeout=40).read()
for block in lzma.decompress(index).decode().split("\n\n"):
    fields = dict(line.split(": ", 1) for line in block.split("\n") if ": " in line and not line.startswith(" "))
    if fields.get("Package") in sys.argv[1:]:
        data = urllib.request.urlopen(BASE + fields["Filename"], timeout=40).read()
        if hashlib.sha256(data).hexdigest() != fields["SHA256"]:
            raise SystemExit("hash mismatch: " + fields["Package"])
        (out / (fields["Package"] + ".deb")).write_bytes(data)
        print(fields["Package"], fields["Version"], len(data), fields.get("Depends", "")[:200])
