#!/usr/bin/env bash
set -e
src=/work/Madeira/wine
export PATH=/work/Madeira/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin:$PATH
mkdir -p /tmp/wine/dlls /ours
cp /from/variadic_imports.c /ours/
cd /tmp/wine
cp -a "$src"/{include,build-arm64ec} .
cp -a "$src/dlls/ntdll" dlls/
for path in "$src"/*; do
    [ -e "${path##*/}" ] || ln -s "$path" .
done
patch -F0 -p0 < /from/signed/pe.patch
cd build-arm64ec
target=dlls/ntdll/arm64ec-windows/ntdll.dll
make -o Makefile -j5 "$target" >/tmp/pe.log 2>&1 || {
    grep -m10 -E 'error:|\*\*\*' /tmp/pe.log || true
    tail -6 /tmp/pe.log
    exit 1
}
arm64ec-w64-mingw32-strip -o /to/ntdll.dll "$target"
