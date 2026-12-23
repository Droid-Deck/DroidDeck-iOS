#!/usr/bin/env bash
# play.sh <seconds> <name>: starts Thumper as Steam's Play button does, waits, and takes a picture and the logs. It never taps: the app may be gone, and then
# the taps and the picture would be of the phone's owner's things.
cd "$(dirname "$0")/.." || exit 1
PY=./venv/Scripts/python.exe
$PY tools/cdp.py SharedJS tools/play-game.js || { echo "Steam does not answer"; exit 1; }
sleep "${1:-20}"
if $PY tools/cdp.py SharedJS tools/status.js 2>/dev/null; then bash tools/pshot.sh "${2:-play}"; else echo "Steam is gone"; fi
for f in probe.log madeira-log.txt; do timeout 60 $PY tools/pull.py Documents/$f logs/$f; done
