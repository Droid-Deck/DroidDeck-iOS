#!/usr/bin/env bash
# win.sh <seconds> <program> [arguments] [folder]: runs one Windows program on the phone without Steam and shows Wine's log. win.sh off: back to Steam.
cd "$(dirname "$0")" || exit 1
export NO_COLOR=1; P=./venv/Scripts/pymobiledevice3.exe; B=dev.macprobe.app.8XFZ738A9L
[ "$1" = off ] && { timeout 30 $P apps rm $B Documents/windows.txt; exit; }
printf '%s\n' "$2" "$3" "$4" > windows.txt; timeout 30 $P apps push $B windows.txt Documents/windows.txt >/dev/null
bash dev.sh run "$1" >/dev/null 2>&1
timeout 30 $P apps pull $B Documents/madeira-log.txt macprobe/madeira-log.txt >/dev/null 2>&1
tr -d '\000' < macprobe/jit.log | tail -4 | cut -c1-300
grep -a -vE "^\[xp|^\[1[0-9]:|\[alert-ring|\[waiters|\[footprint|wineserver-fd|\[furniture|\[iOS env|srv-doorbell|valloc|va-scan|ml95|pool-va|page0|slot#|va-|^\[fex-arena" macprobe/madeira-log.txt | cut -c1-230 > macprobe/win.log
wc -l macprobe/win.log
