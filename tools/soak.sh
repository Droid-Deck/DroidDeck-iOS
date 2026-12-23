#!/usr/bin/env bash
# soak.sh [rounds]: with Steam open and offline, plays and quits Thumper again and again, and tells what is left in memory after each round.
cd "$(dirname "$0")/.." || exit 1
PY=./venv/Scripts/python.exe
for i in $(seq "${1:-10}"); do
  said=$($PY tools/cdp.py SharedJS tools/soak.js 2>&1 | tail -1)
  timeout 60 $PY tools/pull.py Documents/probe.log logs/probe.log >/dev/null
  echo "$i  $said  $(grep -a -c 'game 9.* ended with' logs/probe.log) ended  $(grep -a 'places with' logs/probe.log | tail -1 | grep -o '[0-9]* not the.*')  $(grep -a 'cleaned up' logs/probe.log | tail -1 | cut -c12-130)  $(grep -a 'memory: ' logs/probe.log | tail -1 | grep -o '[0-9]* MB in use')"
  case $said in started*) ;; *) break;; esac
  [[ $said == *never* ]] && break
done
bash tools/crash.sh | head -20
