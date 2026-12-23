#!/usr/bin/env bash
# play.sh <seconds> <name>: starts Thumper as Steam's Play button does, waits, and takes a picture and the logs. It never taps: the app may be gone, and then
# the taps and the picture would be of the phone's owner's things.
cd "$(dirname "$0")" || exit 1
PY=./venv/Scripts/python.exe
$PY cdpq.py SharedJS play-game.js 2>/dev/null || { echo "Steam does not answer"; exit 1; }
sleep "${1:-20}"
if $PY cdpq.py SharedJS status.js 2>/dev/null; then bash pshot.sh "${2:-play}"; else echo "Steam is gone"; fi
for f in probe.log madeira-log.txt; do timeout 60 $PY pull.py Documents/$f macprobe/$f; done
