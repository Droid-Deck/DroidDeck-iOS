#!/usr/bin/env bash
# Converts Valve's Chromium and web helper into conv-cef. Usage: convert-cef.sh <folder with Valve's unpacked packages>
# The helper gets its own copies of the support libraries: on a Mac it is a separate process with separate settings.
D=$(cd "$(dirname "$0")" && pwd -W); cd "$1" || exit 1
rm -rf "$D/conv-cef"
V="webkit_osx/Frameworks/Chromium Embedded Framework.framework/Versions/A"
H="webhelpers_osx/Frameworks/Steam Helper.app/Contents/MacOS"
"$D/../venv/Scripts/python.exe" "$D/../macport.py" "$D/conv-cef" "$V/Chromium Embedded Framework=libcef.dylib" "$V/Libraries/libEGL.dylib" \
  "$V/Libraries/libGLESv2.dylib" "bins_osx/libtier0_s.dylib=libhtier0.dylib" "bins_osx/libvstdlib_s.dylib=libhvstdlib.dylib" "$H/Steam Helper=libhelper.dylib"
mkdir -p "$D/conv-cef/res"; cp "$V/Resources/"*.pak "$V/Resources/"*.dat "$V/Resources/"*.bin "$V/Resources/Info.plist" "$D/conv-cef/res"; cp -r "$V/Resources/en.lproj" "$D/conv-cef/res"
cp "$D/../angle-src/shaders/mtl_internal_shaders_autogen.metal" "$D/conv-cef/res/angle.metal"  # ANGLE's built-in shaders, see MetalFix.m
