#!/usr/bin/env bash
# Builds MacProbe.ipa: main-lib.m, the web helper host, the macOS stand-ins, Valve's libraries and Valve's Chromium.
cd "$(dirname "$0")" || exit 1
set -e
L="/c/Program Files/LLVM/bin"; PY=../venv/Scripts/python.exe
F=(--target=arm64-apple-ios16.0 -isysroot ../src/sdks/iPhoneOS16.5.sdk -fobjc-arc -O1 -g0 -Wall -Wno-incompatible-library-redeclaration -I../cef-src/cef-6478)
K=(-fuse-ld=lld -framework CoreText -framework UIKit -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework QuartzCore -framework WebKit -framework Metal -framework IOSurface)
rm -rf obj MacProbe.ipa; mkdir -p obj
jobs=()
for f in MacShim MacIpc SdlShim SdlWindows MacAbsent MacDraw main-lib PageBridge CefHost MetalFix ValveLoad; do "$L/clang.exe" "${F[@]}" -c $f.m -o obj/$f.o & jobs+=($!); done
"$L/clang.exe" "${F[@]}" -std=c++17 -c HtmlHost.mm -o obj/HtmlHost.o & jobs+=($!)
for j in "${jobs[@]}"; do wait "$j"; done
S=(obj/MacShim.o obj/MacIpc.o obj/SdlShim.o obj/SdlWindows.o obj/MacAbsent.o obj/MacDraw.o)
"$L/llvm-nm.exe" -gjU "${S[@]}" | grep '^_' | sort -u > have.txt
cat conv-lib/shim_symbols.txt conv-cef/shim_symbols.txt | tr -d '\r' | sort -u > need.txt
$PY ../genstubs.py need.txt have.txt obj/Stubs.m conv-cef/shim_data.txt
"$L/clang.exe" "${F[@]}" "${K[@]}" -I. -dynamiclib -install_name @rpath/libMacShim.dylib -undefined dynamic_lookup "${S[@]}" obj/Stubs.m -o obj/libMacShim.dylib
"$L/clang.exe" "${F[@]}" "${K[@]}" -Wl,-export_dynamic -Wl,-rpath,@executable_path/Frameworks obj/main-lib.o obj/PageBridge.o obj/HtmlHost.o obj/CefHost.o obj/MetalFix.o obj/ValveLoad.o -lc++ -o obj/MacProbe
"$L/llvm-nm.exe" -gjU obj/libMacShim.dylib | sort > have.txt
comm -23 need.txt have.txt | sed 's/^/MISSING from shim: /'
libs=(); for f in conv-lib/*.dylib conv-cef/*.dylib; do libs+=("$f=Frameworks/$(basename "$f")"); done
$PY pack.py MacProbe.ipa MacProbe obj/MacProbe=MacProbe Info.plist=Info.plist ../steamui-host/hosthtml.js=hosthtml.js \
  obj/libMacShim.dylib=Frameworks/libMacShim.dylib "${libs[@]}" conv-cef/res=cefres ${FULL:+steamroot=steamroot}
