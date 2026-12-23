"""pull_tree.py <remote folder> <local folder>: copies the files in a folder of the app's data, without the folders in it. Skips ones that are here with the same size."""
import asyncio
import sys
from pathlib import Path

from phone import APP
from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    remote, local = sys.argv[1], Path(sys.argv[2])
    local.mkdir(parents=True, exist_ok=True)
    done = total = 0
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id=APP) as s:
        for n in sorted(await s.listdir(remote)):
            i = await s.stat(remote + "/" + n)
            if i.get("st_ifmt") != "S_IFREG" or (local / n).exists() and (local / n).stat().st_size == i["st_size"]:
                continue
            data = await s.get_file_contents(remote + "/" + n)
            (local / n).write_bytes(data)
            done, total = done + 1, total + len(data)
    print(done, "files,", total // 10**6, "MB")

asyncio.run(main())
