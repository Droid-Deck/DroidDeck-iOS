"""verify_tree.py <bundle id> <folder> <list file> <remote folder>: reads the files back from the phone and compares them with Valve's."""
import asyncio
import hashlib
import sys
from pathlib import Path

from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    same = bad = 0
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id=sys.argv[1]) as s:
        for n in filter(None, (x.strip() for x in Path(sys.argv[3]).read_text().split(chr(10)))):
            there = hashlib.sha256(await s.get_file_contents(sys.argv[4] + "/" + n)).hexdigest()
            here = hashlib.sha256((Path(sys.argv[2]) / n).read_bytes()).hexdigest()
            if there == here:
                same += 1
            else:
                bad += 1
                print("DIFFERENT", n)
    print("%d files identical to Valve's, %d different" % (same, bad))

asyncio.run(main())
