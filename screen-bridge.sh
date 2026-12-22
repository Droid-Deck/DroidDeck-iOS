#!/bin/sh
# Runs in the phone's Alpine: makes LinuxRunner's visible desktop available to the Debian root as DISPLAY :1
command -v socat >/dev/null || apk add socat >/dev/null 2>&1
line=$(ps -o args | grep "x11vnc.*-display" | grep -v grep | head -1)
d=$(echo "$line" | sed 's/.*-display :\([0-9]*\).*/\1/'); a=$(echo "$line" | sed 's/.*-auth \([^ ]*\).*/\1/')
[ -n "$d" ] || { echo "no visible desktop"; exit 1; }
DISPLAY=:$d XAUTHORITY=$a xhost +local: 2>/dev/null || { apk add xhost >/dev/null 2>&1; DISPLAY=:$d XAUTHORITY=$a xhost +local:; }
pkill -f "UNIX-LISTEN:/deb/tmp/.X11-unix/X1" 2>/dev/null; mkdir -p /deb/tmp/.X11-unix; rm -f /deb/tmp/.X11-unix/X1
setsid socat UNIX-LISTEN:/deb/tmp/.X11-unix/X1,fork,mode=777 UNIX-CONNECT:/tmp/.X11-unix/X$d >/socat.log 2>&1 </dev/null &
sleep 1; echo "display :$d available as :1"
