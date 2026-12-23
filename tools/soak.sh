#!/usr/bin/env bash
# soak.sh [rounds] [app ids]: with Steam open and offline, plays and quits those games in turn (Thumper by itself), and tells what is left in memory after each round.
cd "$(dirname "$0")/.." || exit 1
PY=./venv/Scripts/python.exe
apps=("${@:2}"); [ ${#apps[@]} = 0 ] && apps=(356400)
for i in $(seq "${1:-10}"); do
  app=${apps[$(((i - 1) % ${#apps[@]}))]}; sed "s,app = 356400,app = $app," tools/soak.js > logs/soak-now.js
  said=$($PY tools/cdp.py SharedJS logs/soak-now.js 2>&1 | tail -1)
  timeout 60 $PY tools/pull.py Documents/probe.log logs/probe.log >/dev/null
  echo "$i  $app $said  $(grep -a -c 'game 9.* ended with' logs/probe.log) ended  $(grep -a 'places with' logs/probe.log | tail -1 | grep -o '[0-9]* not the.*')  $(grep -a 'cleaned up' logs/probe.log | tail -1 | cut -c12-130)  $(grep -a 'memory: ' logs/probe.log | tail -1 | grep -o '[0-9]* MB in use')"
  case $said in started*) ;; *) break;; esac
  [[ $said == *never* || $said == *itself* ]] && break
done
bash tools/crash.sh | head -20
