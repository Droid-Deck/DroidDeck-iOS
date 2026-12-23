"""pull.py <remote file> <local file>: like `apps pull`, but tries again while the app is writing to the file. Leaves out zero bytes."""
import asyncio
import sys

from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id="dev.macprobe.app.8XFZ738A9L") as s:
        for n in range(6):
            try:
                data = await s.get_file_contents(sys.argv[1])
                break
            except Exception as e:
                print(type(e).__name__, str(e)[:150], flush=True)
                await asyncio.sleep(1)
        else:
            sys.exit(1)
        open(sys.argv[2], "wb").write(data.replace(bytes(1), b""))
        print(len(data))

asyncio.run(main())
