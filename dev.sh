#!/usr/bin/env bash
# dev.sh: build the app's code, copy what changed to the iPhone over USB, start it with JIT unlocked, show the log.
#   dev.sh [secs]        build, copy, start, wait secs (default 8)
#   dev.sh run [secs]    start again without building
#   dev.sh windows       copy Wine (wine/make.sh) and its files to the iPhone
# No signing is involved: the signed shell (macprobe/build-shell.sh, installed once) loads Documents/dev/app.dylib.
cd "$(dirname "$0")" || exit 1
export NO_COLOR=1 MSYS_NO_PATHCONV=1
B=dev.macprobe.app.8XFZ738A9L P=./venv/Scripts/pymobiledevice3.exe PY=./venv/Scripts/python.exe

build() {
  cd macprobe || return 1
  local L="/c/Program Files/LLVM/bin" S="MacShim MacIpc SdlShim SdlWindows MacAbsent MacDraw" A="main-lib PageBridge CefHost MetalFix ValveLoad ValveUpdate Leaks Games" jobs=() f
  local F=(--target=arm64-apple-ios16.0 -isysroot ../src/sdks/iPhoneOS16.5.sdk -fobjc-arc -O1 -g0 -Wall -Wno-incompatible-library-redeclaration -Wno-arc-performSelector-leaks -I../cef-src/cef-6478)
  local K=(-fuse-ld=lld -dynamiclib -undefined dynamic_lookup -Wl,-adhoc_codesign -Wl,-rpath,@loader_path -Wl,-rpath,@loader_path/links
    -framework CoreText -framework UIKit -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework QuartzCore -framework WebKit -framework Metal -framework IOSurface)
  mkdir -p dev; rm -f dev/failed
  for f in $S $A; do
    [ dev/$f.o -nt $f.m ] && [ -z "$(find . -maxdepth 1 -name '*.h' -newer dev/$f.o)" ] && continue
    { "$L/clang.exe" "${F[@]}" -c $f.m -o dev/$f.o || { rm -f dev/$f.o; touch dev/failed; }; } & jobs+=($!)
  done
  [ dev/HtmlHost.o -nt HtmlHost.mm ] || { "$L/clang.exe" "${F[@]}" -std=c++17 -c HtmlHost.mm -o dev/HtmlHost.o || touch dev/failed; } & jobs+=($!)
  for f in "${jobs[@]}"; do wait "$f"; done
  [ -e dev/failed ] && { cd ..; return 1; }
  local s=() a=(dev/HtmlHost.o); for f in $S; do s+=(dev/$f.o); done; for f in $A; do a+=(dev/$f.o); done
  "$L/llvm-nm.exe" -gjU "${s[@]}" | grep '^_' | sort -u > dev/have.txt
  ../$PY ../genstubs.py stand-ins.txt dev/have.txt dev/Stubs.m stand-ins-data.txt >/dev/null &&
  "$L/clang.exe" "${F[@]}" "${K[@]}" -I. -install_name @rpath/libMacShim.dylib "${s[@]}" dev/Stubs.m -o dev/libMacShim.dylib &&
  "$L/clang.exe" "${F[@]}" "${K[@]}" -install_name @rpath/app.dylib "${a[@]}" -lc++ -lz -o dev/app.dylib
  local r=$?; cd ..; return $r
}
start() {
  # The debugger stays attached while the app runs. A crash is shown in macprobe/jit.log.
  [ -s jit.pid ] && kill "$(cat jit.pid)" 2>/dev/null
  $PY jit_host.py $B > macprobe/jit.log 2>&1 & echo $! > jit.pid; disown
  for _ in $(seq 120); do grep -qE "attached to|attach refused|launch failed|did not start|forward exited" macprobe/jit.log && break; sleep 0.5; done
  sleep "${1:-8}"
  cat macprobe/jit.log
  for f in shell.log probe.log; do timeout 25 $P apps pull $B Documents/$f macprobe/$f >/dev/null 2>&1; done
  cat macprobe/shell.log; cp macprobe/probe.log macprobe/lib.log
}
case $1 in
  run) start "$2" ;;
  windows)
    M=${MADEIRA_SRC:-D:/dd-ios-wine/Madeira}/app/Madeira
    (cd wine/out && find libwindows.dylib windows.state arm64ec-windows -type f) > dev-files.txt; $PY push_tree.py $B wine/out dev-files.txt Documents/windows
    OUT=$PWD/wine/out; (cd "$M" && find arm64ec-windows aarch64-windows nls prefix-template.tar.gz -type f | while read -r f; do [ -f "$OUT/$f" ] || echo "$f"; done) > dev-files.txt; $PY push_tree.py $B "$M" dev-files.txt Documents/windows | tail -1 ;;
  *)
    build || { echo "build failed"; exit 1; }
    cp steamui-host/hosthtml.js macprobe/dev/; cp angle-src/shaders/mtl_internal_shaders_autogen.metal macprobe/dev/angle.metal
    ls macprobe/dev | grep -xE "(libMacShim|app).dylib|hosthtml.js|angle.metal" > dev-files.txt
    $PY push_tree.py $B macprobe/dev dev-files.txt Documents/dev && start "$1" ;;
esac
