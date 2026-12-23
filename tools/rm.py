"""rm.py <remote file>: removes one file of the app."""
import asyncio
import sys

from phone import APP
from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id=APP) as s:
        at = sys.argv[1]
        await s.rm_single(at)

asyncio.run(main())
