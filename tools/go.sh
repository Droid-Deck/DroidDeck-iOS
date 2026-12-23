#!/usr/bin/env bash
# go.sh <name> [seconds]: development loop. Starts Steam on the phone, opens Thumper's page offline, presses Play, and fetches a picture and the logs.
cd "$(dirname "$0")/.." || exit 1
bash dev.sh 18 2>&1 | grep -E "error|warning|copied"
./venv/Scripts/python.exe tools/cdp.py SharedJS tools/open-game.js; echo; sleep 3
bash tools/play.sh "${2:-30}" "$1" >/dev/null 2>&1
timeout 60 ./venv/Scripts/python.exe tools/pull.py Documents/madeira-log.txt logs/madeira-log.txt
grep -a -E "game 9|game: |windows: |FAILED" logs/probe.log | cut -c1-160 | tail -8
