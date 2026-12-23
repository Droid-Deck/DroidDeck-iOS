#!/usr/bin/env bash
# again.sh <name> [times]: starts Steam, then plays and quits Thumper that many times, with the clean-up's report and the memory in use after each.
cd "$(dirname "$0")/.." || exit 1
PY=./venv/Scripts/python.exe
bash dev.sh 18 2>&1 | grep -E "error|warning"
$PY tools/cdp.py SharedJS tools/open-game.js; echo; sleep 3
for i in $(seq "${2:-3}"); do
  bash tools/play.sh 18 "$1-$i" || break
  $PY tools/cdp.py SharedJS tools/quit-game.js 2>&1 | tail -1; sleep 14
  timeout 60 $PY tools/pull.py Documents/probe.log logs/probe.log >/dev/null
  echo; echo "--- $i"; grep -a -E "game 9|windows: |memory" logs/probe.log | tail -8 | cut -c1-170
done
bash tools/crash.sh 2>/dev/null | head -24
