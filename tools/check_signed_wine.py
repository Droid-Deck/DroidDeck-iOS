"""Check a private iPhone shell log for a signed Wine session and clean relaunch."""
import argparse
from pathlib import Path
import re


def sessions(text, loader=False, apiset=False, kernel=False, attach=False, ucrt=False, helper=False):
    ucrt = ucrt or helper
    attach = attach or ucrt
    kernel = kernel or attach
    starts = text.split("Signed Wine: starting server")[1:]
    if not starts:
        raise ValueError("No Wine process start")
    outcomes = []
    for number, run in enumerate(starts, 1):
        end = re.search(r"Signed Wine: session ended (-?\d+), debugger (\d+)", run)
        if not end or end.group(2) != "0":
            raise ValueError(f"Session {number} did not end without a debugger")
        code = int(end.group(1))
        if code not in (0, 75):
            raise ValueError(f"Session {number} stopped with unexpected status {code}")
        stages = ["Signed Wine: server ready", "Signed Wine: server connected, machine 8664 EC 1",
                  "Signed Wine: dispatchers bound, TEB 1 PEB 1",
                  "Signed Wine: init_process_done status 0, TEB 1 PEB 1",
                  "Signed Wine: process query 0, matching PEB 1"]
        if loader or apiset or kernel:
            stages += ["Signed Wine: entering Windows loader",
                       "Signed Wine: LdrInitializeThunk reached loader_init with matching TEB",
                       "Signed Wine: process heap and parameters ready",
                       "Signed Wine: loader initialized main module, ntdll, TLS and locale"]
            if apiset or kernel:
                stages.append(", API set mapped")
            if kernel:
                stages.append("Signed Wine: Wine resolved kernelbase and kernel32 imports")
            if attach:
                stages.append("Signed Wine: kernelbase and kernel32 process attach passed")
            if ucrt:
                stages.append("Signed Wine: ucrtbase process attach passed")
        if code == 0:
            stages += ["Wine call: 9 bytes, CRC32 CBF43926, Wine thread 1, debugger 0",
                       "FEX IR: 800 bytes matched, Proton cases 54, Wine return 1, debugger 0"]
            if helper:
                stages.append("Signed Wine: entering Proton steam.exe")
        stages += [f"windows: ended with {code}", "windows: cleaned up in ", "(0 more open than before)"]
        remaining = run[:end.start()]
        for stage in stages:
            _, found, remaining = remaining.partition(stage)
            if not found:
                raise ValueError(f"Session {number} missing ordered evidence for {stage}")
        outcomes.append(code)
    return outcomes


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--cancel-relaunch", action="store_true")
    parser.add_argument("--loader", action="store_true", help="require Windows loader initialization")
    parser.add_argument("--apiset", action="store_true", help="require loader initialization and API set mapping")
    parser.add_argument("--kernel", action="store_true", help="also require Wine kernelbase and kernel32 import fixups")
    parser.add_argument("--attach", action="store_true", help="require Wine DLL process attach after fixups")
    parser.add_argument("--ucrt", action="store_true", help="also require the C runtime entry point")
    parser.add_argument("--wine-log", type=Path, help="verify DLL entry returns in the last session's Madeira log")
    parser.add_argument("--steam-dlls", action="store_true", help="require every signed Steam dependency to attach")
    parser.add_argument("--helper", action="store_true", help="require Proton's no-argument command handler")
    args = parser.parse_args()
    args.steam_dlls |= args.helper
    if args.steam_dlls and not args.wine_log:
        parser.error("--steam-dlls needs --wine-log")
    args.ucrt |= args.steam_dlls
    results = sessions(args.log.read_text(encoding="utf-8", errors="replace"), args.loader, args.apiset,
                       args.kernel, args.attach or args.wine_log is not None, args.ucrt, args.helper)
    if args.wine_log:
        wine = args.wine_log.read_text(encoding="utf-8", errors="replace")
        if args.steam_dlls:
            header = Path(__file__).resolve().parents[1] / "wine/SignedModules.h"
            expected = {"ntdll.dll", *(line.split('"')[1] for line in header.read_text().splitlines())}
            attached = set(re.findall(r'signed DLL entry returned success: L"([^"]+)"', wine))
            if expected - attached:
                parser.error(f"Missing successful DLL entries for {sorted(expected - attached)}")
        modules = ["ntdll.dll", "kernelbase.dll", "kernel32.dll"]
        if args.ucrt:
            modules.append("ucrtbase.dll")
        for module in modules:
            _, found, wine = wine.partition(f'signed DLL entry returned success: L"{module}"')
            if not found:
                parser.error(f"No ordered DLL entry return for {module}")
        if args.helper:
            if "module not found for forward" in wine:
                parser.error("Unresolved forwarded export")
            for command in ("steam-runtime-steam-remote", "steam"):
                _, found, wine = wine.partition(f"signed Proton command forwarding: {command}\n")
                if not found:
                    parser.error(f"Missing Proton forwarding attempt for {command}")
    if results[-1] != 0 or (args.cancel_relaunch and [75, 0] != results[-2:]):
        parser.error("Expected a successful final session after the requested lifecycle")
    print("Verified session exit codes", results)
