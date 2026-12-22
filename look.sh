#!/usr/bin/env bash
# look.sh [secs]: wait for the new copy, run it, then show the filtered log, any crash and a screenshot (shots/cef1.png)
cd "$(dirname "$0")" || exit 1
bash mp.sh "${2:-after}" "${1:-16}"
bash pshot.sh cef1 & bash crash.sh 28 > crash.txt & wait
sed -n '/cef: initialized/,$p' macprobe/lib.log | grep -vE "GURLHelper|spurious|crash_reporting|helper argument|dlopen|shim:|check.cc" | cut -c1-240 |
  awk '{k=$0; gsub(/[0-9]+/,"",k); if (c[k]++<3) print}' | tail -75
echo "--- shim"; sed -n '/cef: initialized/,$p' macprobe/lib.log | grep "shim:" | tail -8
cat crash.txt
