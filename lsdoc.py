import asyncio,sys
from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService
async def main():
    async with await HouseArrestService.create(lockdown=await create_using_usbmux(), bundle_id=sys.argv[1]) as s:
        for n in sorted(await s.listdir(sys.argv[2])):
            st=await s.stat(sys.argv[2]+"/"+n); print(st.get("st_size"),st.get("st_mtime"),n)
asyncio.run(main())
