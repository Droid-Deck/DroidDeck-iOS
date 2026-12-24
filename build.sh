#!/usr/bin/env bash
# build.sh: builds build/DroidDeck.ipa, unsigned; the tool that installs it on an iPhone signs it. Works with Xcode on a Mac and with LLVM and an
# iPhoneOS SDK (src/sdks/*.sdk) elsewhere.
#   build.sh code       only the code that dev.sh copies to the phone: build/app.dylib and build/libMacShim.dylib
#   VERSION=1.2.3 build.sh
set -e
cd "$(dirname "$0")"
here=$(pwd -W 2>/dev/null || pwd)  # with a drive on Windows
export MSYS_NO_PATHCONV=1
if command -v xcrun >/dev/null; then
  CC=(xcrun --sdk iphoneos clang) NM=(xcrun nm) PY=python3
else
  SDK=$(echo src/sdks/*.sdk) LLVM=${LLVM:-/c/Program Files/LLVM/bin}
  CC=("$LLVM/clang" -isysroot "$SDK" -fuse-ld=lld) NM=("$LLVM/llvm-nm") PY=./venv/Scripts/python.exe
fi
FLAGS=(--target=arm64-apple-ios16.0 -fobjc-arc -O1 -g0 -Wall -Wno-incompatible-library-redeclaration -Wno-arc-performSelector-leaks -Wno-unused-command-line-argument -Iapp -Iapp/cef)
LIB=(-dynamiclib -undefined dynamic_lookup -Wl,-adhoc_codesign -Wl,-rpath,@loader_path -Wl,-rpath,@loader_path/links)
FRAMEWORKS=(-framework UIKit -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework CoreText -framework QuartzCore -framework Metal
  -framework IOSurface -framework GameController -framework CoreHaptics -framework AVFAudio -framework AudioToolbox -framework UniformTypeIdentifiers)
SHIM=(MacShim MacIpc SdlShim SdlWindows DeckPad SteamInput MacAbsent MacFiles MacDraw MacAudio)   # what a Mac has and an iPhone lacks
APP=(App CefHost MetalFix ValveLoad Leaks Games Proton Controls Gamescope)
SHELL_PARTS=(shell Setup OwnGames ValveUpdate Unlock)                                 # the signed program
mkdir -p build
rm -f build/failed

jobs=()
for f in "${SHIM[@]}" "${APP[@]}" "${SHELL_PARTS[@]}"; do
  [ build/$f.o -nt app/$f.m ] && [ -z "$(find app wine -maxdepth 1 \( -name '*.h' -o -name '*.js' \) -newer build/$f.o)" ] && continue
  { "${CC[@]}" "${FLAGS[@]}" -c app/$f.m -o build/$f.o || { rm -f build/$f.o; touch build/failed; }; } & jobs+=($!)
done
for j in "${jobs[@]}"; do wait "$j"; done
[ ! -e build/failed ]
get() {  # get <folder> <repository> <commit or tag>
  [ "$(cat $1/.version 2>/dev/null)" = "$3" ] && return
  rm -rf "$1"; mkdir -p "$1"
  curl -fsSL "https://codeload.github.com/$2/tar.gz/$3" | tar xz -C "$1" --strip-components=1 && echo "$3" > "$1/.version"
}
. app/mangohud/build.sh
. app/sdl/build.sh
mango
sdl
objects() { for f in "$@"; do echo build/$f.o; done; }

# Stand-ins for the Mac functions that Valve's libraries name and that nothing above has
"${NM[@]}" -gjU $(objects "${SHIM[@]}") | grep '^_' | sort -u > build/have.txt
sed 's/_REAL$//' build/sdl/names.txt >> build/have.txt
$PY app/genstubs.py app/stand-ins.txt build/have.txt build/Stubs.m app/stand-ins-data.txt >/dev/null
"${CC[@]}" "${FLAGS[@]}" "${LIB[@]}" "${FRAMEWORKS[@]}" -install_name @rpath/libMacShim.dylib $(objects "${SHIM[@]}") build/Stubs.m "${SDL[@]}" -framework CoreMotion -Wl,-dead_strip -o build/libMacShim.dylib
"${CC[@]}" "${FLAGS[@]}" "${LIB[@]}" "${FRAMEWORKS[@]}" -install_name @rpath/app.dylib $(objects "${APP[@]}") "${MANGO[@]}" -lc++ -lz -o build/app.dylib
[ "$1" = code ] && exit

# The helper that unlocks the app, and its Rust part, of which the app has the pairing
export CARGO_TARGET_DIR=$here/build/unlock-ios IPHONEOS_DEPLOYMENT_TARGET=16.0
if [ -n "$SDK" ]; then export SDKROOT=$(cygpath -m "$PWD/$SDK") CC_aarch64_apple_ios=$(cygpath -m "$LLVM/clang.exe") AR_aarch64_apple_ios=$(cygpath -m "$LLVM/llvm-ar.exe"); fi
cargo build -q --release --target aarch64-apple-ios --manifest-path unlock/Cargo.toml
RUST=(build/unlock-ios/aarch64-apple-ios/release/libunlock.a -framework Security -framework SystemConfiguration -Wl,-dead_strip -Wl,-S -Wl,-x)
"${CC[@]}" "${FLAGS[@]}" -framework Foundation -Wl,-e,_NSExtensionMain -fapplication-extension unlock/helper.m "${RUST[@]}" -o build/UnlockHelper
"${CC[@]}" "${FLAGS[@]}" "${FRAMEWORKS[@]}" -Wl,-export_dynamic $(objects "${SHELL_PARTS[@]}") "${RUST[@]}" -lz -o build/DroidDeck
# Tools that install the app ask Apple for the rights that they find here. Only a Mac can write them; iloader gives this one by itself.
if command -v codesign >/dev/null; then codesign -f -s - --entitlements app/DroidDeck.entitlements build/DroidDeck; fi
# Our part of Wine, unless wine/pack.py has just made it
url=$(grep -o 'https://[^"]*' app/windows-pack.json) zip=wine/out/$(basename "$url")
mkdir -p wine/out
[ -s "$zip" ] || curl -fsSL -o "$zip" "$url" || gh release download "$(basename "$zip" .zip)" -R Droid-Deck/DroidDeck-iOS -D wine/out
$PY app/pack.py build/DroidDeck.ipa "${VERSION:-0.0.0}"
