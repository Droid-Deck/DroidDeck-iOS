"""touch.py <step>...: touches, buttons and screenshots over one connection to the iPhone. Touches and screenshots are made only while the app is in front.

Places are points of the 430 x 932 screen held upright; names stand for the on-screen controls.
  a b x y l1 r1 l2 r2 steam quick menu view up down left right pad game    tap that control; a:2 holds it for 2 s
  tap:X,Y[,SECONDS]          tap another place
  drag:X,Y,X2,Y2[,SECONDS]
  chord:NAME,NAME[,SECONDS]  two controls at once, as two fingers (chord:steam,x)
  wait:SECONDS
  type:TEXT                  types it on a keyboard that is plugged into the phone for the run (US layout)
  key:USAGE[,SECONDS]        one key by its USB number (40 is Enter, 41 Escape, 79 to 82 the arrows)
  shot:NAME                  screenshot to shots/NAME.png, and a third of its size to shots/NAME_s.png
  home                       the home button
  open:X,Y                   taps the app's icon there; only if its blue dot is at that place (see dev.sh wait)
"""
import asyncio
import io
import sys
from pathlib import Path

from phone import UDID
from PIL import Image
from pymobiledevice3.remote.core_device.hid_service import ASCII_TO_HID, IndigoHIDService, touch_session
from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
from pymobiledevice3.services.dvt.instruments.screenshot import Screenshot

SHOTS = Path(__file__).resolve().parent.parent / "shots"
PLACES = {"a": (187, 825), "b": (230, 868), "x": (230, 782), "y": (273, 825), "l1": (340, 77), "r1": (340, 855), "l2": (395, 77), "r2": (395, 855),
          "steam": (24, 438), "quick": (24, 503), "menu": (24, 558), "view": (24, 374), "up": (126, 177), "down": (74, 177), "left": (100, 142),
          "right": (100, 212), "pad": (408, 466), "game": (406, 602)}


async def main():
    async with UserspaceRsdTunnel(serial=UDID) as rsd, DvtProvider(rsd) as dvt, Screenshot(dvt) as screen, IndigoHIDService(rsd) as hand:
        async def shot():
            return Image.open(io.BytesIO(await screen.get_screenshot())).convert("RGB")

        async def in_front():
            # The app shows itself lying down, except for its setup screen, which is known by its colour at the edges. Other apps of an iPhone stand up.
            image = await shot()
            w, h = image.size
            edges = [image.getpixel(at) for at in ((12, h * n // 10) for n in range(2, 9))]
            if w < h and any(abs(a - b) > 4 for edge in edges for a, b in zip(edge, (14, 20, 27))):
                sys.exit("the app is not in front; nothing was touched or kept")
            return image

        keys = keyboard = session = None

        async def press(seconds, *usages):
            await keys.send_keyboard(keyboard, usages)
            await asyncio.sleep(seconds)
            await keys.send_keyboard(keyboard)
            await asyncio.sleep(0.05)

        for step in sys.argv[1:]:
            name, _, rest = step.partition(":")
            numbers = [float(n) for n in rest.split(",")] if rest and name not in ("shot", "type", "chord") else []
            if name in ("type", "key"):
                await in_front()
                if keys is None:
                    session = touch_session(rsd)
                    keys = await session.__aenter__()
                    keyboard = await keys.create_keyboard_service()
            if name == "type":
                for character in rest:
                    usage, shift = ASCII_TO_HID[character]
                    if shift:  # held first, as a hand does: in one report the letter may be seen before it
                        await keys.send_keyboard(keyboard, (0xE1,))
                        await asyncio.sleep(0.04)
                    await press(0.04, *((0xE1, usage) if shift else (usage,)))
            elif name == "key":
                await press(numbers[1] if len(numbers) > 1 else 0.08, int(numbers[0]))
            elif name == "wait":
                await asyncio.sleep(numbers[0])
            elif name == "shot":
                image = await in_front()
                image.save(SHOTS / f"{rest}.png")
                image.resize((image.width // 3, image.height // 3)).save(SHOTS / f"{rest}_s.png")
            elif name == "home":
                await hand.send_button(0x0C, 0x40, 1)
                await asyncio.sleep(0.05)
                await hand.send_button(0x0C, 0x40, 2)
            elif name == "open":
                image = await shot()
                red, green, blue = image.getpixel((int(numbers[0] * image.width / 430), int(numbers[1] * image.height / 932)))
                if image.width > image.height or not (red < 130 < green < 200 and blue > 220):
                    sys.exit("the app's icon is not there; nothing was touched")
                await hand.tap(numbers[0] / 430, numbers[1] / 932, 0.12)
            elif name == "chord":
                await in_front()
                first, second, *seconds = rest.split(",")
                (x, y), (x2, y2) = PLACES[first], PLACES[second]
                await hand.drag(x / 430, y / 932, x / 430, y / 932, 5, float(seconds[0]) if seconds else 0.3, second=(x2 / 430, y2 / 932, x2 / 430, y2 / 932))
                await asyncio.sleep(0.25)
            elif name == "drag":
                await in_front()
                x, y, x2, y2, *seconds = numbers
                seconds = seconds[0] if seconds else 0.3
                await hand.drag(x / 430, y / 932, x2 / 430, y2 / 932, max(int(seconds * 20), 5), seconds)
            else:
                await in_front()
                x, y, *seconds = numbers if name == "tap" else (*PLACES[name], *numbers)
                await hand.tap(x / 430, y / 932, seconds[0] if seconds else 0.12)
                await asyncio.sleep(0.25)
        if session is not None:
            await session.__aexit__(None, None, None)


asyncio.run(main())
