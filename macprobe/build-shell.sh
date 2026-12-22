#!/usr/bin/env bash
# Builds Shell.ipa, the only part that needs signing (install it once with iloader). Everything else goes through dev.sh.
cd "$(dirname "$0")" || exit 1
set -e
"/c/Program Files/LLVM/bin/clang.exe" --target=arm64-apple-ios16.0 -isysroot ../src/sdks/iPhoneOS16.5.sdk -fobjc-arc -O1 -Wall -fuse-ld=lld \
  -framework UIKit -framework Foundation -framework WebKit -framework Metal -framework IOSurface -Wl,-export_dynamic shell.m -o Shell
../venv/Scripts/python.exe pack.py Shell.ipa MacProbe Shell=MacProbe Info.plist=Info.plist
