"""Restart the configured development app and check one installed i386 game's Wine loader."""
import argparse
import asyncio
from pathlib import Path
from time import monotonic


async def run(game, bench):
    from phone import APP, UDID, phone
    from check_pe32_start import verify
    from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
    from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl
    from pymobiledevice3.services.house_arrest import HouseArrestService

    parts = game.split("/")
    if (len(parts) < 2 or any(p in ("", ".", "..") for p in parts) or
            not game.lower().endswith(".exe") or any(c in game for c in '"\\\r\n')):
        raise ValueError("Expected a path relative to Steam's common directory")
    async with await HouseArrestService.create(lockdown=await phone(), bundle_id=APP) as files:
        path = "Library/Application Support/home/Steam/steamapps/common"
        for part in parts:
            if part not in await files.listdir(path):
                raise ValueError(f"Missing Steam path component (case sensitive): {part}")
            path += "/" + part
    args = ["--signed-steam", "--signed-steam-windows", "--fex-test", "--fex-loader", "--fex-pe32", game]
    if bench:
        args.append("--fex-bench")
    async with UserspaceRsdTunnel(serial=UDID) as rsd, DvtProvider(rsd) as dvt, ProcessControl(dvt) as pc:
        pid = await pc.launch(APP, arguments=args, kill_existing=True, start_suspended=False)
    marker = f"FEX test: pid {pid}\n"
    print(f"Started {parts[-1]} loader diagnostic in PID {pid}", flush=True)
    deadline = monotonic() + 75
    await asyncio.sleep(15)
    async with await HouseArrestService.create(lockdown=await phone(), bundle_id=APP) as files:
        async def read(name):
            data = await files.get_file_contents("Documents/" + name)
            return data.replace(b"\0", b"").decode("utf-8", "replace")

        while monotonic() < deadline:
            shell = await read("shell.log")
            _, found, latest = shell.partition(marker)
            if found and ("session ended" in latest or "FEX IR: launch failed" in latest):
                break
            await asyncio.sleep(1)
        else:
            raise TimeoutError("No fresh loader result. Check the signed build and Steam startup.")
        logs = [shell, await read("madeira-log.txt"), await read("probe.log")]
    folder = Path(__file__).resolve().parents[1] / "build" / f"loader-{pid}"
    folder.mkdir(parents=True, exist_ok=True)
    for name, data in zip(("shell", "wine", "probe"), logs):
        (folder / f"{name}.log").write_text(data, encoding="utf-8")
    print(f"Logs in {folder}")
    if bench:
        samples = [line for line in latest.splitlines() if line.startswith("Wine bridge: ")]
        if len(samples) != 4:
            raise ValueError("Incomplete Wine bridge benchmark")
        print(*samples, sep="\n")
    if f"requesting i386 game {parts[-1]}\n" not in latest or "i386 LdrInitializeThunk" not in latest:
        raise ValueError("Selected game did not reach Wine's loader")
    print(verify(*logs))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", help="Steam common path, e.g. 'Limbo/limbo.exe'")
    parser.add_argument("--bench", action="store_true", help="Time serial and batched Wine PID calls")
    options = parser.parse_args()
    try:
        asyncio.run(run(options.game, options.bench))
    except (TimeoutError, ValueError) as error:
        parser.exit(1, f"{error}\n")
