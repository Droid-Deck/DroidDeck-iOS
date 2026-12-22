#!/usr/bin/env bash
# Builds MacProbe.ipa: the test app, the macOS stand-ins and Valve's converted Mac libraries.
cd "$(dirname "$0")" || exit 1
set -e
CC="/c/Program Files/LLVM/bin/clang.exe"
F=(--target=arm64-apple-ios16.0 -isysroot ../src/sdks/iPhoneOS16.5.sdk -fobjc-arc -fuse-ld=lld -O1 -g0 -Wall -Wno-incompatible-library-redeclaration
   -framework UIKit -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework QuartzCore -framework CoreImage -framework WebKit)
rm -rf Payload MacProbe.ipa; A=Payload/MacProbe.app; mkdir -p $A/Frameworks
"$CC" "${F[@]}" -dynamiclib -install_name @rpath/libMacShim.dylib -undefined dynamic_lookup MacShim.m MacIpc.m -o $A/Frameworks/libMacShim.dylib
"$CC" "${F[@]}" -Wl,-export_dynamic -Wl,-rpath,@executable_path/Frameworks "${MAIN:-main-ui.m}" -o $A/MacProbe
cp converted/*.dylib $A/Frameworks/; cp Info.plist $A/
cp ../steamui-host/{carrier,bridge}.js $A/; [ -z "$STEAMUI" ] || cp -r "$STEAMUI" $A/steamui
"/c/Program Files/LLVM/bin/llvm-nm.exe" -gjU $A/Frameworks/libMacShim.dylib | sort > have.txt
tr -d '\r' < converted/shim_symbols.txt | sort | comm -23 - have.txt | sed 's/^/MISSING from shim: /'
../venv/Scripts/python.exe -c "
import shutil; shutil.make_archive('MacProbe', 'zip', '.', 'Payload')"; mv MacProbe.zip MacProbe.ipa; ls -la MacProbe.ipa $A $A/Frameworks
