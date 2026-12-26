#!/usr/bin/env bash
# Use a read-only completed Wine build and write only the private probe and state map.
set -e
R=/work/Madeira W=/work/Madeira/wine J=5
export IPHONE_SDK=/work/iPhoneOS.sdk
cd "$R"
mkdir -p /ours/out /tmp/obj
cp /from/*.m /from/*.h /from/state.py /ours/
cp /work/obj/*.o /tmp/obj/
cp app/Madeira/libntdll_unix.a /tmp/
cp build/ntdll-unix/{loader,server,signal_arm64}_ios.c /tmp/
# Share Madeira's initial i386 register setup with the signed child.
awk '/^void init_syscall_frame\(/ {frame=1}
     frame && /XMM_SAVE_AREA32 \*fpu = .*i386_context/ {copy=1}
     copy {print}
     copy && /fpux_to_fpu/ {exit}' /tmp/signal_arm64_ios.c > /tmp/i386_start.inc
grep -q 'i386_context->Eip' /tmp/i386_start.inc
patch -F0 -d /tmp -p0 < /from/signed/start.patch
patch -F0 -d /ours -p0 < /from/signed/windows.patch
(
    export PATH=/opt/iphone/bin:$PATH
    BUILD_DIR=$R/build/ntdll-unix
    WINE_SRC=$W WINE_BUILD=$W/build-macos SDK=$IPHONE_SDK OBJ_DIR=/tmp
    SUCCEEDED=0 FAILED=0
    source <(awk '/^compile_one\(\)/ {copy=1} copy {print} copy && /^}/ {exit}' "$BUILD_DIR/build.sh")
    for name in loader server signal_arm64; do
        compile_one /tmp/${name}_ios.c "$name" -I"$BUILD_DIR"
        if (( FAILED )); then head -40 /tmp/"$name".err; exit 1; fi
    done
    llvm-ar-19 rcs /tmp/libntdll_unix.a /tmp/{loader,server,signal_arm64}.o
)
source <(sed -e 's|O=/work/obj |O=/tmp/obj |' -e 's|$A/lib{ntdll_unix,|/tmp/libntdll_unix.a $A/lib{|' /from/link.sh)
link
cp /ours/out/windows.state /to/
cd /to
mapfile -t modules < <(cut -d '"' -f2 /from/SignedModules.h)
sha256sum libwindows.dylib windows.state ntdll.dll "${modules[@]}" steam.exe > signed-wine.sha256
