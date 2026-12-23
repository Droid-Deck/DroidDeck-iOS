#!/usr/bin/env bash
# play.sh <seconds> <name>: with a game's page open in Steam, presses Play, waits, and takes a picture and the logs.
cd "$(dirname "$0")" || exit 1
export NO_COLOR=1; P=./venv/Scripts/pymobiledevice3.exe; B=dev.macprobe.app.8XFZ738A9L
bash tap.sh $((430-202)) 198; sleep 4
if ./venv/Scripts/python.exe cdpq.py "Big Picture" dialog-buttons.js | grep -q '"Cancel @'; then bash tap.sh $((430-165)) 450; sleep 2; bash tap.sh $((430-215)) 515; fi
sleep "${1:-20}"; bash pshot.sh "${2:-play}"
for f in probe.log madeira-log.txt; do timeout 40 $P apps pull $B Documents/$f macprobe/$f >/dev/null 2>&1; done
tail -4 macprobe/jit.log | cut -c1-300
