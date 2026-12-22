#!/usr/bin/env bash
# Converts the Valve libraries MacProbe needs into conv-lib. Usage: convert.sh <folder with Valve's unpacked packages>
D=$(cd "$(dirname "$0")" && pwd -W); cd "$1" || exit 1
rm -rf "$D/conv-lib"
B=bins_osx
"$D/../venv/Scripts/python.exe" "$D/../macport.py" "$D/conv-lib" $B/{crashhandler,libtier0_s,libvstdlib_s,libaudio,filesystem_stdio}.dylib \
  bins_client_osx/steamclient.dylib $B/{chromehtml,libvideo,vgui2_s,steamservice,friendsui,steamui}.dylib
