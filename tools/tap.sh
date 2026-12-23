#!/usr/bin/env bash
# tap.sh X Y [shot-name]: taps (HOLD=seconds) the 430x932 screen (portrait points), then a screenshot. Look at a new pshot.sh first: only ever tap in this app.
cd "$(dirname "$0")/.." || exit 1
export NO_COLOR=1
P=./venv/Scripts/pymobiledevice3.exe
read -r x y < <(awk "BEGIN{print $1/430, $2/932}"); name=${3:-tap}
timeout 25 $P developer core-device ${TAP_SERVICE:-hid} tap --userspace --hold "${HOLD:-0.2}" "$x" "$y" 2>&1 | tail -2 | cut -c1-300
sleep "${WAIT:-1}"
timeout 25 $P developer dvt screenshot --userspace "shots/$name.png" 2>&1 | grep -i error | cut -c1-200
./venv/Scripts/python.exe -c "
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB')
im.resize((im.width // 3, im.height // 3)).save(sys.argv[2])" "shots/$name.png" "shots/${name}_s.png"
