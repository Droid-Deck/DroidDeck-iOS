"""Keep the Valve package URLs and hashes matching a personal Steam build."""
import asyncio
import json
from pathlib import Path
import re
import sys
from urllib.request import urlopen


def packages(raw, version):
    stamp = re.search(rb'"version"\s+"(\d+)"', raw)
    if not stamp or stamp[1] != version:
        raise ValueError("Steam has changed. Update the installed client before preparing it.")
    entries = {}
    for name, body in re.findall(rb'"(\w+)"\s*\{([^{}]*)\}', raw):
        fields = dict(re.findall(rb'"(file|sha2|size)"\s+"([^"]+)"', body))
        if len(fields) == 3:
            url = fields[b"file"]
            if (re.fullmatch(rb'[\w.-]+', url) and url.startswith(name + b".zip.")
                    and re.fullmatch(rb'[0-9a-f]{64}', fields[b"sha2"]) and fields[b"size"].isdigit()):
                entries[name.decode()] = [url.decode(), fields[b"sha2"].decode(), int(fields[b"size"])]
    return entries


async def pin(stage, files):
    version = (stage / "steam-build.txt").read_bytes()
    if not version.isdigit():
        raise ValueError("Missing Steam build number")
    lists = {}
    for system in ("osx", "linuxarm64"):
        with urlopen("https://client-update.fastly.steamstatic.com/steam_client_" + system, timeout=30) as response:
            lists[system] = packages(response.read(), version)
    source = lists["osx"]
    source["bins_misc_linuxarm64"] = lists["linuxarm64"]["bins_misc_linuxarm64"]
    folder = "Documents/valve/" + version.decode() + "/have/"
    selected = {}
    for name in await files.listdir(folder):
        if name not in source or source[name][1].encode() != await files.get_file_contents(folder + name):
            raise ValueError("Steam package mismatch: " + name)
        selected[name] = source[name]
    if not {"bins_osx", "bins_client_osx", "webhelpers_osx", "webkit_osx", "steamui_websrc_all", "bins_misc_linuxarm64"} <= selected.keys():
        raise ValueError("Incomplete Steam installation")
    (stage / "steam-packages.json").write_text(json.dumps(dict(version=version.decode(), packages=selected), sort_keys=True))


async def main(stage):
    from phone import APP, phone
    from pymobiledevice3.services.house_arrest import HouseArrestService
    async with await HouseArrestService.create(lockdown=await phone(), bundle_id=APP) as files:
        await pin(stage, files)


if __name__ == "__main__":
    asyncio.run(main(Path(sys.argv[1])))
