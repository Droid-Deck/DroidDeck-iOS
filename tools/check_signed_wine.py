"""Check a private iPhone shell log for a signed Wine session and clean relaunch."""
import argparse
from pathlib import Path
import re


def sessions(text):
    starts = text.split("Signed Wine: starting server")[1:]
    if not starts:
        raise ValueError("No Wine process start")
    outcomes = []
    for number, run in enumerate(starts, 1):
        end = re.search(r"Signed Wine: session ended (\d+), debugger (\d+)", run)
        if not end or end.group(2) != "0":
            raise ValueError(f"Session {number} did not end without a debugger")
        code = int(end.group(1))
        if code not in (0, 75):
            raise ValueError(f"Session {number} stopped with unexpected status {code}")
        stages = ["Signed Wine: server ready", "Signed Wine: server connected, machine 8664 EC 1",
                  "Signed Wine: dispatchers bound, TEB 1 PEB 1",
                  "Signed Wine: init_process_done status 0, TEB 1 PEB 1",
                  "Signed Wine: process query 0, matching PEB 1"]
        if code == 0:
            stages += ["Wine call: 9 bytes, CRC32 CBF43926, Wine thread 1, debugger 0",
                       "FEX IR: 800 bytes matched, Proton cases 54, Wine return 1, debugger 0"]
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
    args = parser.parse_args()
    results = sessions(args.log.read_text(encoding="utf-8", errors="replace"))
    if results[-1] != 0 or (args.cancel_relaunch and [75, 0] != results[-2:]):
        parser.error("Expected a successful final session after the requested lifecycle")
    print("Verified session exit codes", results)
