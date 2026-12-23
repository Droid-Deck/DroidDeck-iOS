#!/usr/bin/env bash
# pshot.sh <name>: screenshot of the phone to shots/<name>.png and a third-size shots/<name>_s.png
cd "$(dirname "$0")/.." || exit 1
NO_COLOR=1 timeout 25 ./venv/Scripts/pymobiledevice3.exe developer dvt screenshot --userspace "shots/$1.png" 2>&1 | grep -i error
./venv/Scripts/python.exe -c "
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB')
im.resize((im.width // 3, im.height // 3)).save(sys.argv[2])" "shots/$1.png" "shots/$1_s.png"
