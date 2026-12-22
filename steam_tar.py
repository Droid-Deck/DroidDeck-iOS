"""Download Valve's linuxarm64 Steam client packages, verify them and write one tar for /home/steam.

steam_tar.py <cache dir> <out.tar> [channel]
"""
import hashlib
import io
import re
import stat
import sys
import tarfile
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

CDN = "https://client-update.steamstatic.com/"
cache, out = Path(sys.argv[1]), Path(sys.argv[2])
channel = sys.argv[3] if len(sys.argv) > 3 else "steamdeck_publicbeta"
cache.mkdir(parents=True, exist_ok=True)
name = f"steam_client_{channel}_linuxarm64"
manifest = urllib.request.urlopen(CDN + name, timeout=30).read()
text = manifest.decode()
version = re.search(r'"version"\s+"(\d+)"', text)[1]
parts = []
for block, body in re.findall(r'\n\t"([^"]+)"\s*\n\t\{(.*?)\n\t\}', text, re.S):
    if block.endswith(("_all", "_linuxarm64_linuxarm64")):
        fields = dict(re.findall(r'\n\t\t"(file|sha2|size)"\s+"([^"]+)"', body))
        parts.append((block, fields["file"], fields["sha2"].lower()))


def fetch(part):
    block, file, sha = part
    path = cache / file
    if not path.exists() or hashlib.sha256(path.read_bytes()).hexdigest() != sha:
        data = urllib.request.urlopen(CDN + file, timeout=60).read()
        if hashlib.sha256(data).hexdigest() != sha:
            raise SystemExit("hash mismatch: " + file)
        path.write_bytes(data)
    return block, path


with ThreadPoolExecutor(6) as pool:
    files = list(pool.map(fetch, sorted(parts)))
print("version", version, "packages", len(files), "all hashes OK", flush=True)

ROOT = "home/steam/.local/share/Steam/"
seen = {}
with tarfile.open(out, "w", format=tarfile.GNU_FORMAT) as tar:
    def add(path, data=None, link=None, mode=0o644, directory=False):
        info = tarfile.TarInfo(path)
        info.uid = info.gid = 1000
        info.mode = 0o755 if directory else mode
        if directory:
            info.type = tarfile.DIRTYPE
        elif link is not None:
            info.type, info.linkname = tarfile.SYMTYPE, link
        else:
            info.size = len(data)
        tar.addfile(info, io.BytesIO(data) if data is not None else None)

    def parents(path):
        pieces = path.split("/")[:-1]
        for i in range(2, len(pieces) + 1):
            folder = "/".join(pieces[:i])
            if folder not in seen:
                seen[folder] = True
                if i > 2:
                    add(folder, directory=True)

    count = 0
    for block, path in files:
        with zipfile.ZipFile(path) as archive:
            for item in archive.infolist():
                target = ROOT + item.filename.replace("\\", "/")
                if target.endswith("/"):
                    parents(target + "x")
                    continue
                parents(target)
                data = archive.read(item)
                unix = item.external_attr >> 16
                if stat.S_ISLNK(unix):
                    add(target, link=data.decode())
                else:
                    run = data[:4] == b"\x7fELF" or data[:2] == b"#!" or unix & 0o111
                    add(target, data, mode=0o755 if run else 0o644)
                count += 1
    parents(ROOT + "package/x")
    add(ROOT + f"package/{name}.manifest", manifest)
    add(ROOT + "package/beta", (channel + "\n").encode())
    add(ROOT + "steamrtarm32", link="/home/steam/.local/share/Steam/steamrtarm64")
    parents("home/steam/.steam/x")
    base = "/home/steam/.local/share/Steam"
    for link, target in {"root": "", "steam": "", "bin64": "/steamrtarm64", "sdkarm64": "/linuxarm64",
                         "binarm64": "/steamrtarm64"}.items():
        add("home/steam/.steam/" + link, link=base + target)
print("files", count, "tar MB", out.stat().st_size >> 20)
