#!/usr/bin/env bash
# xshot.sh [name]: capture the phone's virtual X screen to shots/<name>.png
cd "$(dirname "$0")" || exit 1
timeout 25 bash ish.sh 'chroot /deb /usr/bin/env -i PATH=/usr/bin:/bin DISPLAY=:0 xwd -root -silent | gzip -1' | gunzip > x.xwd && ./venv/Scripts/python.exe xshot.py x.xwd "shots/${1:-x}.png"
