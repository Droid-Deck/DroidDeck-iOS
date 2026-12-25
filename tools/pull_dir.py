"""pull_dir.py <remote folder> <local folder>: the files of one folder"""
import asyncio
import os
import sys

from phone import APP, phone
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    os.makedirs(sys.argv[2], exist_ok=True)
    async with await HouseArrestService.create(lockdown=await phone(), bundle_id=APP) as s:
        for name in await s.listdir(sys.argv[1]):
            if not await s.isdir(f"{sys.argv[1]}/{name}"):
                open(os.path.join(sys.argv[2], name), "wb").write(await s.get_file_contents(f"{sys.argv[1]}/{name}"))

asyncio.run(main())
