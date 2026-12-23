"""pull.py <remote file> <local file>: like `apps pull`, but tries again while the app is writing to the file. Logs (.txt, .log) lose their zero bytes."""
import asyncio
import sys

from phone import APP
from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id=APP) as s:
        for n in range(6):
            try:
                data = await s.get_file_contents(sys.argv[1])
                break
            except Exception as e:
                print(type(e).__name__, str(e)[:150], flush=True)
                await asyncio.sleep(1)
        else:
            sys.exit(1)
        if sys.argv[1].endswith((".txt", ".log")):
            data = data.replace(bytes(1), b"")
        open(sys.argv[2], "wb").write(data)
        print(len(data))

asyncio.run(main())
