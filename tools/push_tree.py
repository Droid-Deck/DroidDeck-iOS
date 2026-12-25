"""push_tree.py <bundle id> <folder> <list file> <remote folder> [only]: copies the listed files as they are, skipping ones already there unchanged.
In the place of a folder and its list there can be a zip and "-" for all that is in it.
only: also removes everything else from the remote folder."""
import asyncio
import hashlib
import json
import sys
import zipfile
from pathlib import Path

from phone import phone
from pymobiledevice3.services.house_arrest import HouseArrestService

bundle, base, remote = sys.argv[1], Path(sys.argv[2]), sys.argv[4]
pack = zipfile.ZipFile(base) if base.suffix == ".zip" else None
names = pack.namelist() if pack else Path(sys.argv[3]).read_text().split(chr(10))


async def there(s, path):
    """what the phone says of a file, which changes when anything else writes it"""
    try:
        at = await s.stat(path)
    except Exception:
        return None
    return "%s %s" % (at["st_size"], at["st_mtime"])


async def main():
    sent_file = Path("sent/%s.json" % remote.replace("/", "_"))
    sent = json.loads(sent_file.read_text()) if sent_file.exists() else {}
    async with await HouseArrestService.create(lockdown=await phone(), bundle_id=bundle) as s:
        for n in filter(None, (x.strip() for x in names)):
            data = pack.read(n) if pack else (base / n).read_bytes()
            key, sha = remote + "/" + n, hashlib.sha256(data).hexdigest()
            if sent.get(key) == [sha, await there(s, key)]:
                continue
            await s.makedirs(key.rsplit("/", 1)[0])
            await s.set_file_contents(key, data)
            sent[key] = [sha, await there(s, key)]
            sent_file.parent.mkdir(exist_ok=True)
            sent_file.write_text(json.dumps(sent))
            print("copied %s, %.1f MB, sha256 %s" % (n, len(data) / 1e6, sha[:12]), flush=True)

        if sys.argv[5:] == ["only"]:
            wanted = {remote + "/" + n.strip() for n in names}
            async for folder, _, files in s.walk(remote):
                for f in files:
                    if folder + "/" + f not in wanted:
                        await s.rm_single(folder + "/" + f)
                        sent.pop(folder + "/" + f, None)
                        print("removed", f)
            sent_file.write_text(json.dumps(sent))

asyncio.run(main())
