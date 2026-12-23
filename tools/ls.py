"""ls.py <remote folder or file>: sizes and times of what the app keeps there."""
import asyncio
import sys

from phone import APP
from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id=APP) as s:
        at = sys.argv[1]
        for n in sorted(await s.listdir(at)):
            i = await s.stat(at + "/" + n)
            print(i.get("st_mtime"), i.get("st_ifmt"), i.get("st_size"), n, i.get("LinkTarget") or "")

try:
    asyncio.run(main())
except Exception as e:
    raise SystemExit(f"{sys.argv[1]}: {e}")
