"""push_tree.py <bundle id> <folder> <list file> <remote folder>: copies the listed files as they are, skipping ones already there unchanged."""
import asyncio
import hashlib
import json
import sys
from pathlib import Path

from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService

bundle, base, names, remote = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3]).read_text().split(chr(10)), sys.argv[4]


async def main():
    sent_file = Path("sent/%s.json" % remote.replace("/", "_"))
    sent = json.loads(sent_file.read_text()) if sent_file.exists() else {}
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id=bundle) as s:
        for n in filter(None, (x.strip() for x in names)):
            data = (base / n).read_bytes()
            key, sha = remote + "/" + n, hashlib.sha256(data).hexdigest()
            if sent.get(key) == sha:
                continue
            await s.makedirs(key.rsplit("/", 1)[0])
            await s.set_file_contents(key, data)
            sent[key] = sha
            sent_file.parent.mkdir(exist_ok=True)
            sent_file.write_text(json.dumps(sent))
            print("copied %s, %.1f MB, sha256 %s" % (n, len(data) / 1e6, sha[:12]), flush=True)

asyncio.run(main())
