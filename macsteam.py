"""macsteam.py <manifest> <out-dir> <package...>: download Valve's Mac client packages, check their SHA-256, unzip them"""
import concurrent.futures
import hashlib
import re
import sys
import urllib.request
import zipfile
from pathlib import Path

manifest, out = Path(sys.argv[1]).read_text(), Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)


def fetch(name):
    m = re.search(r'"%s"\s*\{\s*"file"\s*"([^"]+)"\s*"size"\s*"(\d+)"\s*"sha2"\s*"([0-9a-f]+)"' % re.escape(name), manifest)
    file, sha = m.group(1), m.group(3)
    data = urllib.request.urlopen("https://client-update.fastly.steamstatic.com/" + file, timeout=50).read()
    if hashlib.sha256(data).hexdigest() != sha:
        raise SystemExit("hash mismatch: " + name)
    path = out / (name + ".zip")
    path.write_bytes(data)
    with zipfile.ZipFile(path) as z:
        z.extractall(out / name)
        return "%s %d bytes, %d files" % (name, len(data), len(z.namelist()))


with concurrent.futures.ThreadPoolExecutor(6) as pool:
    for line in pool.map(fetch, sys.argv[3:]):
        print(line)
