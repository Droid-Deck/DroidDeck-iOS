"""Check a private iPhone shell log for a signed Wine session and clean relaunch."""
import argparse
from pathlib import Path
import re


def verify_child(wine, status, round_trip=False, entry_rva=4096):
    patterns = [
        r'NtCreateUserProcess: image=.*wine-call\.exe"',
        r'\[Wine child\] teb=0x[0-9a-f]+ child_peb=(0x[0-9a-f]+) \(parent_peb=(0x[0-9a-f]+)\)',
        r'\[Wine child\] init_first_thread ret=0, pid=[1-9]\d*, tid=[1-9]\d*',
        r'\[x64-image\] .*wine-call\.exe" (0x[0-9a-f]+)\+(0x[45]000) mapped without a pool copy',
        r'\[Wine child\] PE loaded: Machine=0x8664 TransferAddress=(0x[0-9a-f]+) ImageBase=(0x[0-9a-f]+)',
        rf'\[Wine child thread\] child exited with code {status}\b',
        rf'NtTerminateProcess\(handle=0x0, exit_code={status:#x}\)',
    ]
    if "signed Proton command forwarding:" in wine:
        raise ValueError("Unexpected command forwarding instead of the child launch")
    values = []
    for pattern in patterns:
        match = re.search(pattern, wine)
        if not match:
            raise ValueError(f"Missing Wine child evidence for {pattern}")
        values.extend(int(value, 16) for value in match.groups())
        wine = wine[match.end():]
    child, parent, mapping, size, entry, base = values
    if round_trip and size != 0x5000:
        raise ValueError("Wrong child image size for writable fixture")
    if not child or not parent or child == parent or not base or base != mapping or not 0 < entry_rva < size or entry != base + entry_rva:
        raise ValueError("Inconsistent child process or entry address")
    return base


def verify_snapshot(text, base, round_trip=False):
    run = text.rsplit("Signed Wine: starting server", 1)[-1]
    snapshot = re.search(r"Signed Wine: snapshot (16384|20480) bytes at (0x[0-9a-f]+)", run)
    data = re.search(r"Signed Wine: CRC input from child RVA (\d+) at (0x[0-9a-f]+)", run)
    if not snapshot or not data or snapshot.end() > data.start() or int(snapshot[2], 16) != base:
        raise ValueError("Snapshot or CRC input does not match Wine's mapped child")
    offset = int(snapshot[1]) - 8192
    if int(data[1]) != offset or int(data[2], 16) != base + offset:
        raise ValueError("CRC input does not match the guest data address")
    if round_trip or offset == 12288:
        fill = re.search(r"Signed Wine: RtlFillMemory child RVA 12296 at (0x[0-9a-f]+), 1 bytes, first 57\b",
                         run[snapshot.end():data.start()])
        if offset != 12288 or not fill or int(fill[1], 16) != base + offset + 8:
            raise ValueError("Missing mapped Wine write before CRC")


def verify_heap(body, stack, image, crc, cancelled=False):
    heap = re.search(r"created Wine heap (0x[0-9a-f]+)", body)
    blocks = re.findall(r"allocated (\d+) bytes at (0x[0-9a-f]+)", body)
    if not heap or not int(heap[1], 16) or [int(size) for size, _ in blocks] != [128, 8192]:
        raise ValueError("Missing Wine heap or live allocations")
    first, second = [int(address, 16) for _, address in blocks]
    ranges = sorted([(stack, 65536), (image, 20480), (first, 128), (second, 8192)])
    if not ranges[0][0] or any(a+n > b for (a, n), (b, _) in zip(ranges, ranges[1:])):
        raise ValueError("Overlapping Wine memory ranges")
    setup = [heap[0], f"allocated 128 bytes at {first:#x}", f"allocated 8192 bytes at {second:#x}"]
    if cancelled:
        if "freed " in body or "destroyed Wine heap" in body:
            raise ValueError("Guest released allocations before cancellation")
        return setup + ["Signed Wine: cancelling with two live allocations",
                        "Signed Wine: heap cleanup 1, outstanding blocks 2"]
    return setup + [f"RtlFillMemory heap offset 24 at {first+24:#x}, 1 bytes, first 57",
            f"CRC input from heap offset 4088 at {second+4088:#x}", crc,
            f"freed {first:#x}, remaining 8192", f"freed {second:#x}, remaining 0",
            f"destroyed Wine heap {heap[1]}"]


def verify_stack(run, code, heap=False):
    match = re.search(r"Signed Wine: guest stack (0x[0-9a-f]+) size 65536, image size 20480, data sections [1-9]\d*", run)
    if not match or not int(match[1], 16):
        raise ValueError("No guest stack allocation")
    stack = int(match[1], 16)
    body, released, after = run[match.end():].partition("Signed Wine: guest stack release 0\n")
    if not released or f"Signed Wine: child returning {code}" not in after:
        raise ValueError("Missing guest stack release before child exit")
    cancelled = "Signed Wine: cancelling with two live allocations" in body
    if cancelled and code != 75:
        raise ValueError("Live heap cancellation did not return 75")
    if code and not cancelled:
        if "created Wine heap" in body and "heap cleanup 1," not in body and "destroyed Wine heap" not in body:
            raise ValueError("Missing heap cleanup on cancellation")
        return
    image = re.search(r"Signed Wine: snapshot 20480 bytes at (0x[0-9a-f]+)", body)
    if not image or stack < int(image[1], 16) + 20480 and int(image[1], 16) < stack + 65536:
        raise ValueError("Missing or overlapping guest memory")
    verify_snapshot(body, int(image[1], 16), True)
    crc = "Wine call: 9 bytes, CRC32 CBF43926, Wine thread 1, debugger 0"
    use_heap = heap or "created Wine heap" in body
    start = 65424 if use_heap else 65456
    stages = ["CRC input from child RVA 12288", crc,
              f"RtlFillMemory stack offset {start+8} at {stack+start+8:#x}, 1 bytes, first 57",
              f"CRC input from stack offset {start} at {stack+start:#x}", crc]
    if use_heap:
        stages.extend(verify_heap(body, stack, int(image[1], 16), crc, cancelled))
    if not cancelled:
        stages.append("FEX IR: 800 bytes matched")
    for stage in stages:
        _, found, body = body.partition(stage)
        if not found:
            raise ValueError(f"Missing ordered guest call evidence for {stage}")


def sessions(text, loader=False, apiset=False, kernel=False, attach=False, ucrt=False, helper=False, child=False,
             steam_windows=False, stack=False, heap=False, entry_rva=4096, guest_calls=False):
    ucrt = ucrt or helper or child
    attach = attach or ucrt
    kernel = kernel or attach
    starts = text.split("Signed Wine: starting server")[1:]
    if not starts:
        raise ValueError("No Wine process start")
    if steam_windows and text.count("Signed Wine: resolved Steam gameclient CreateInterface, debugger 0") != len(starts):
        raise ValueError("Missing signed Steam library")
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
        if child:
            stages.append("Signed Wine: entering Proton steam.exe")
            if steam_windows:
                stages.append("Signed Wine: LdrInitializeThunk reached loader_init with matching TEB")
            stages += ["Signed Wine: init_process_done status 0, TEB 1 PEB 1",
                       "Signed Wine: process query 0, matching PEB 1",
                       f"Signed Wine: registered AMD64 child, distinct PEB, entry RVA {entry_rva}\n"]
            if code == 0:
                stages.append("Signed Wine: FEX lifted mapped Win64 child entry, debugger 0")
            if (entry_rva != 4096 or guest_calls) and (code == 0 or "FEX lifted mapped" in run):
                section = re.search(r"code RVA (\d+) size (\d+), FEX PC (0x[0-9a-f]+)", run)
                image = re.search(r"snapshot (\d+) bytes at (0x[0-9a-f]+)", run)
                if not section or not image:
                    raise ValueError("Missing mapped code range")
                start, length = int(section[1]), int(section[2])
                if not start <= entry_rva < start + length <= int(image[1]) or int(section[3], 16) != int(image[2], 16) + entry_rva:
                    raise ValueError("FEX PC outside the mapped entry section or wrong RVA")
                if guest_calls and (code == 0 or "cancelling with two live allocations" in run):
                    callees = re.findall(r"Signed Wine: FEX callee RVA (\d+), PC (0x[0-9a-f]+)", run)
                    if len(callees) != 1:
                        raise ValueError("Expected one FEX callee translation per session")
                    rva, pc = int(callees[0][0]), int(callees[0][1], 16)
                    if rva == entry_rva or not start <= rva < start + length or pc != int(image[2], 16) + rva:
                        raise ValueError("Wrong FEX callee address")
                    stages.append(f"Signed Wine: FEX callee RVA {rva}, PC {pc:#x}")
        if code == 0:
            stages.append("Wine call: 9 bytes, CRC32 CBF43926, Wine thread 1, debugger 0")
            if guest_calls:
                stages.append("FEX IR: 3 guest calls, 2 translated functions, 12 Wine imports")
            stages.append("FEX IR: 800 bytes matched, Proton cases 54, Wine return 1, debugger 0")
            if helper:
                stages.append("Signed Wine: entering Proton steam.exe")
        if child:
            stages.append(f"Signed Wine: child returning {code}")
        stages += [f"windows: ended with {code}", "windows: cleaned up in ", "(0 more open than before)"]
        remaining = run[:end.start()]
        if stack:
            verify_stack(remaining, code, heap)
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
    parser.add_argument("--entry-rva", type=lambda n: int(n, 0), default=4096, help="expected AMD64 child entry RVA")
    parser.add_argument("--cancel-live-heap", action="store_true", help="require cancellation with two live blocks then relaunch")
    parser.add_argument("--loader", action="store_true", help="require Windows loader initialization")
    parser.add_argument("--apiset", action="store_true", help="require loader initialization and API set mapping")
    parser.add_argument("--kernel", action="store_true", help="also require Wine kernelbase and kernel32 import fixups")
    parser.add_argument("--attach", action="store_true", help="require Wine DLL process attach after fixups")
    parser.add_argument("--ucrt", action="store_true", help="also require the C runtime entry point")
    parser.add_argument("--wine-log", type=Path, help="verify DLL entry returns in the last session's Madeira log")
    parser.add_argument("--steam-dlls", action="store_true", help="require every signed Steam dependency to attach")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--helper", action="store_true", help="require Proton's no-argument command handler")
    mode.add_argument("--child", action="store_true", help="require Proton to launch a mapped x86-64 child")
    mode.add_argument("--steam-windows", action="store_true", help="check the child with Proton's Steam windows")
    parser.add_argument("--steam-log", type=Path, help="require live SteamClient017 connections in probe.log")
    parser.add_argument("--mapped", action="store_true", help="match the last snapshot and CRC pointer to Wine's image base")
    parser.add_argument("--round-trip", action="store_true", help="require Wine to modify the child buffer before CRC")
    parser.add_argument("--stack", action="store_true", help="check image and stack calls and every guest stack release")
    parser.add_argument("--heap", action="store_true", help="require live allocations, heap calls, frees and heap destruction")
    parser.add_argument("--guest-calls", action="store_true", help="check three calls to one cached x86-64 callee")
    args = parser.parse_args()
    if args.steam_log and not args.steam_windows:
        parser.error("--steam-log needs --steam-windows")
    args.child |= args.steam_windows
    args.heap |= args.cancel_live_heap or args.guest_calls
    args.cancel_relaunch |= args.cancel_live_heap
    args.stack |= args.heap
    args.round_trip |= args.stack
    args.mapped |= args.round_trip
    if args.mapped and not args.child:
        parser.error("--mapped needs --child or --steam-windows")
    args.steam_dlls |= args.helper or args.child
    if args.steam_dlls and not args.wine_log:
        parser.error("--steam-dlls needs --wine-log")
    args.ucrt |= args.steam_dlls
    results = sessions(args.log.read_text(encoding="utf-8", errors="replace"), args.loader, args.apiset,
                       args.kernel, args.attach or args.wine_log is not None, args.ucrt, args.helper, args.child,
                       args.steam_windows, args.stack, args.heap, args.entry_rva, args.guest_calls)
    if args.cancel_live_heap:
        runs = args.log.read_text(encoding="utf-8", errors="replace").split("Signed Wine: starting server")[1:]
        if len(runs) < 2 or "Signed Wine: cancelling with two live allocations" not in runs[-2]:
            parser.error("Expected live heap cancellation before the final run")
    if args.wine_log:
        wine = args.wine_log.read_text(encoding="utf-8", errors="replace")
        if args.steam_windows:
            if args.steam_log:
                probe = args.steam_log.read_text(encoding="utf-8", errors="replace")
                calls = re.findall(r"game: probe SteamClient017 pipe (\d+) user (\d+)", probe)
                if calls != [("1", "1")] * len(results):
                    parser.error("Expected one successful Steam pipe and global user connection per session")
                if "signed mode, debugger absent, launching Steam" not in args.log.read_text(errors="replace", encoding="utf-8"):
                    parser.error("Missing signed Steam launch")
            for pattern in (r"\[steam-start\] direct start: .* \(app 0\) published",
                            r"\[unixlib\] lsteamclient .* -> 64-bit table",
                            r"\[win-pos\] .* vis=\{40,40,440,340\} .* visible=0",
                            r"\[win-pos\] .* vis=\{0,0,1,1\} .* visible=0"):
                if not re.search(pattern, wine):
                    parser.error(f"Missing Steam setup evidence for {pattern}")
            if "unable to load native steamclient" in wine or "Unhandled exception" in wine:
                parser.error("Steam setup failed")
            for line in wine.splitlines():
                if "Failed to connect to Steam" in line or "err:steam:setup_steam_files" in line:
                    if args.steam_log:
                        parser.error("Proton Steam registry connection or file setup failed")
                    print("Steam integration gap", line.split("err:")[-1])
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
        if args.steam_dlls and "module not found for forward" in wine:
            parser.error("Unresolved forwarded export")
        if args.child:
            base = verify_child(wine, results[-1], args.round_trip, args.entry_rva)
            if args.mapped:
                verify_snapshot(args.log.read_text(encoding="utf-8", errors="replace"), base, args.round_trip)
        if args.helper:
            for command in ("steam-runtime-steam-remote", "steam"):
                _, found, wine = wine.partition(f"signed Proton command forwarding: {command}\n")
                if not found:
                    parser.error(f"Missing Proton forwarding attempt for {command}")
    if results[-1] != 0 or (args.cancel_relaunch and [75, 0] != results[-2:]):
        parser.error("Expected a successful final session after the requested lifecycle")
    print("Verified session exit codes", results)
