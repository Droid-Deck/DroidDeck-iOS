#!/usr/bin/env bash
# crash.sh: fetch and read the app's newest crash report
cd "$(dirname "$0")/.." || exit 1
export PYMOBILEDEVICE3_UDID=$(cat .phone) NO_COLOR=1 MSYS_NO_PATHCONV=1; P=./venv/Scripts/pymobiledevice3.exe
N=$(timeout 25 $P crash ls 2>/dev/null | grep -i "/DroidDeck-" | sort | tail -1)
[ "$N" = "$(cat crashdir/last.txt 2>/dev/null)" ] && { echo "no new crash"; exit; }
timeout 25 $P crash pull crashdir "$N" >/dev/null 2>&1; echo "$N" > crashdir/last.txt
./venv/Scripts/python.exe tools/crash.py "crashdir$N" | head -${1:-45}
