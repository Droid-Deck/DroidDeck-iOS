#!/usr/bin/env bash
set -e
src=/work/Madeira/wine
export PATH=/work/Madeira/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin:$PATH
mkdir -p /tmp/wine/dlls /ours
cp /from/variadic_imports.c /ours/
cd /tmp/wine
cp -a "$src"/{include,build-arm64ec} .
cp -a "$src"/dlls/{ntdll,kernelbase,kernel32,msvcrt,ucrtbase} dlls/
for path in "$src"/dlls/*; do
    [ -e "dlls/${path##*/}" ] || ln -s "$path" dlls/
done
for path in "$src"/*; do
    [ -e "${path##*/}" ] || ln -s "$path" .
done
patch -F0 -p0 < /from/signed/pe.patch
cd build-arm64ec
targets=()
for dll in ntdll kernelbase kernel32 ucrtbase; do
    targets+=("dlls/$dll/arm64ec-windows/$dll.dll")
done
make -o Makefile -j5 "${targets[@]}" >/tmp/pe.log 2>&1 || {
    grep -m10 -E 'error:|\*\*\*' /tmp/pe.log || true
    tail -6 /tmp/pe.log
    exit 1
}
for target in "${targets[@]}"; do
    arm64ec-w64-mingw32-strip -o "/to/${target##*/}" "$target"
done
