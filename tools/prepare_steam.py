"""Prepare the installed client's ARM64 libraries for a local signed build."""
import asyncio
from pathlib import Path
from tempfile import mkdtemp
from pin_steam import pin

from phone import APP, UDID, phone
from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl
from pymobiledevice3.services.house_arrest import HouseArrestService


async def main():
    if not APP.startswith("com.droiddeck.ios.") or not UDID:
        raise SystemExit("Set .phone and .phone-app for this installation.")
    async with await HouseArrestService.create(lockdown=await phone(), bundle_id=APP) as files:
        if "stage.log" in await files.listdir("Documents"):
            await files.rm_single("Documents/stage.log")
        async with UserspaceRsdTunnel(serial=UDID) as tunnel, DvtProvider(tunnel) as dvt, ProcessControl(dvt) as pc:
            await pc.launch(APP, arguments=["--prepare-steam"], kill_existing=True, start_suspended=False)
        for _ in range(90):
            await asyncio.sleep(1)
            if "stage.log" not in await files.listdir("Documents"):
                continue
            log = await files.get_file_contents("Documents/stage.log")
            if b"stage failed" in log:
                raise SystemExit("Preparation failed. Check Documents/stage.log.")
            if b"stage complete" in log:
                break
        else:
            raise SystemExit("No completed staging run. Check Documents/shell.log and the installed Steam files.")
        folder = "Documents/steam-stage/"
        names = await files.listdir(folder)
        if len(names) != 23 or "steam-build.txt" not in names:
            raise SystemExit("Incomplete Steam staging directory.")
        build = Path(__file__).resolve().parent.parent / "build"
        build.mkdir(exist_ok=True)
        stage = Path(mkdtemp(prefix="steam-", dir=build))
        for name in names:
            if Path(name).name != name or not (name.endswith(".dylib") or name == "steam-build.txt"):
                raise SystemExit("Unexpected staging file.")
            data = await files.get_file_contents(folder + name)
            if not data or len(data) != (await files.stat(folder + name))["st_size"]:
                raise SystemExit("Incomplete transfer of " + name)
            (stage / name).write_bytes(data)
        for name in names:
            await files.rm_single(folder + name)
        await pin(stage, files)
        print(stage)


if __name__ == "__main__":
    asyncio.run(main())
