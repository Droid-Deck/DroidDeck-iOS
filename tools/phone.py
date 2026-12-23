"""The phone and the app that the tools work with. .phone-app has the app's id, with what the signing tool added, and .phone the iPhone's UDID, so that no
other iPhone that happens to be connected is touched."""
import os
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = (HERE / ".phone-app").read_text().strip()
UDID = os.environ["PYMOBILEDEVICE3_UDID"] = (HERE / ".phone").read_text().strip()


async def phone():
    from pymobiledevice3.lockdown import create_using_usbmux
    return await create_using_usbmux(serial=UDID)
