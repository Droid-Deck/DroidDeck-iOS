"""Correlate i386 loader or Peggle startup diagnostics across shell, Wine and Steam logs."""
import argparse
from pathlib import Path
import re


def ordered(text, patterns):
    groups = []
    for pattern in patterns:
        match = re.search(pattern, text)
        if not match:
            raise ValueError(f"Missing ordered startup evidence for {pattern}")
        groups.extend(match.groups())
        text = text[match.end():]
    return groups


def verify(shell, wine, probe):
    prefix, *runs = shell.split("Signed Wine: requesting i386 game ")
    if not runs or "signed mode, debugger absent, launching Steam" not in prefix:
        raise ValueError("No signed Steam game diagnostic")
    if probe.count("game: probe SteamClient017 pipe 1 user 1") != len(runs):
        raise ValueError("Missing Steam client connection")
    launch, window, pid, tid, entry, base, module, thunk, released = ordered(wine, [
        r'NtCreateUserProcess: image=L"([^"]+)"',
        r"\[Wine child\] i386 image wine machine=0x14c window=(0x[0-9a-f]+) reserve=0x0",
        r"\[Wine child\] init_first_thread ret=0, pid=([1-9]\d*), tid=([1-9]\d*)",
        r"\[Wine child\] PE loaded: Machine=0x14c TransferAddress=(0x[0-9a-f]+) ImageBase=(0x[0-9a-f]+)",
        r"i386 ntdll bound: ntdll_handle=(0x[1-9a-f]\w*) LdrInitializeThunk=(0x[1-9a-f]\w*)",
        r"\[wow-window\] slot \d+ B=(0x[0-9a-f]+) released",
        r"\[Wine child thread\] child exited with code 75\b", "Wineserver thread joined",
    ])
    name = runs[-1].splitlines()[0]
    if (launch.replace("\\\\", "\\").lower() != "c:\\game\\"+name.lower() or
            window != released or not int(window, 16)):
        raise ValueError("Wrong game or guest window")
    if "Signed Wine: i386 LdrInitializeThunk" in runs[-1]:
        program, stack, size, pc, blocks, returns, stop, delta = ordered(runs[-1], [
            "resolved Steam gameclient CreateInterface, debugger 0",
            "Signed Wine: entering Proton steam.exe",
            rf"i386 LdrInitializeThunk {thunk} program (0x[0-9a-f]+) ESP (0x[0-9a-f]+)",
            rf"i386 child base {module} entry {thunk} TEB32 0x[1-9a-f]\w* PEB32 0x[1-9a-f]\w*",
            r"FEX x86: Wine mapped (\d+) bytes, debugger 0",
            r"FEX x86: stopped at (0x[0-9a-f]+), (\d+) blocks, (\d+) returns, 0 Wine calls, debugger 0, (.+)",
            "Signed Wine: child returning 75", r"windows: cleaned up in .* \((-?\d+) more open than before\)",
            "Signed Wine: session ended 75, debugger 0",
        ])
        if (int(program, 16)+int(window, 16) != int(entry, 16) or not int(stack, 16) or
                not all(0 <= int(addr, 16)-int(module, 16) < int(size) for addr in (thunk, pc)) or
                int(blocks) < 14 or int(returns) < 1):
            raise ValueError("Wine loader progress mismatch")
        result = f"{name} loader only: {blocks} blocks, {returns} returns, stopped at {pc} {stop}, FD delta {delta}"
        if int(delta):
            raise ValueError(f"Unbalanced cleanup: {result}")
        return result
    api = "Signed Wine: x86 kernel32.dll!"
    guest_base, guest_pc, size, blocks, returns, stop = ordered(runs[-1], [
        r"^Peggle\.exe\n", "resolved Steam gameclient CreateInterface, debugger 0",
        "Signed Wine: entering Proton steam.exe",
        r"i386 child base (0x[0-9a-f]+) entry (0x[0-9a-f]+) TEB32 0x[1-9a-f]\w* PEB32 0x[1-9a-f]\w* stack 0x[1-9a-f]\w* size \d+",
        r"FEX x86: Wine mapped (\d+) bytes, debugger 0",
        api+"GetSystemTimeAsFileTime value 0, output 1, debugger 0",
        api+f"GetCurrentProcessId value {pid}, output 0, debugger 0",
        api+f"GetCurrentThreadId value {tid}, output 0, debugger 0",
        api+r"GetTickCount value \d+, output 0, debugger 0",
        api+"QueryPerformanceCounter value 1, output 1, debugger 0",
        r"FEX x86: stopped at 0x[0-9a-f]+, (\d+) blocks, (\d+) returns, 5 Wine calls, debugger 0, (kernel32.dll!GetStartupInfoA)",
        "Signed Wine: child returning 75", r"windows: cleaned up in .* \(0 more open than before\)",
        "Signed Wine: session ended 75, debugger 0",
    ])
    if (int(base, 16) != int(window, 16)+int(guest_base, 16) or
            int(entry, 16) != int(window, 16)+int(guest_pc, 16) or
            not 0 <= int(entry, 16)-int(base, 16) < int(size) or int(blocks) < 13 or int(returns) < 2):
        raise ValueError("Image or startup progress mismatch")
    return f"Peggle startup only: {blocks} blocks, {returns} returns, stopped at {stop}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("shell", "wine", "probe"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    print(verify(*(p.read_text(encoding="utf-8", errors="replace") for p in (args.shell, args.wine, args.probe))))
