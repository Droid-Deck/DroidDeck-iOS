#!/usr/bin/env bash
# mp.sh run [secs] | log | push <file>: start MacProbe and read its log, or put a file in its Documents folder
cd "$(dirname "$0")" || exit 1
export NO_COLOR=1 MSYS_NO_PATHCONV=1
B=dev.macprobe.app.8XFZ738A9L; P=./venv/Scripts/pymobiledevice3.exe
log() { timeout 25 $P apps pull $B Documents/probe.log macprobe/lib.log >/dev/null 2>&1; wc -l macprobe/lib.log; }
case $1 in
  run) bash iphone.sh kill $B >/dev/null 2>&1; bash iphone.sh launch $B 2>&1 | tail -1; sleep "${2:-10}"; log ;;
  log) log ;;
  push) timeout 25 $P apps push $B "$2" "Documents/$(basename "$2")" 2>&1 | tail -1 ;;
esac
# mp.sh after [secs]: wait until a newly installed copy is in place (its folder name changes), then run
if [ "$1" = after ]; then
  place() { timeout 15 $P apps query $B 2>/dev/null | grep -m1 -oE "Application/[0-9A-F-]+/MacProbe.app"; }
  old=$(cat place.txt 2>/dev/null)
  for _ in $(seq 40); do
    new=$(place)
    [ -n "$new" ] && [ "$new" != "$old" ] && { echo "$new" > place.txt; bash mp.sh run "${2:-10}"; exit; }
    sleep 1
  done
  echo "no new copy was installed"
fi
# mp.sh do <js file> [secs]: run a script in the page (window 2 is `w`), then read the log
if [ "$1" = do ]; then
  { echo "(() => { const w = [...document.querySelectorAll('iframe')].pop().contentWindow, d = w.document;"; cat "$2"; echo "})()"; } > do.js
  timeout 25 $P apps push $B do.js Documents/do.js >/dev/null 2>&1; sleep "${3:-3}"; log
fi
