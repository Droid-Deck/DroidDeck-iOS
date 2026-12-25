#!/usr/bin/env bash
# Builds the iPhone half of Wine in a container.
#   make.sh sync          fetch Madeira's pinned sources (GPL-3) and put them, our patches and the iPhone SDK in a Docker volume
#   make.sh sync valve    just Valve's Wine (Proton's)
#   make.sh <steps...>    run steps of inside.sh there: setup headers libs server ntdll win32u dlls llvm dxmt mesa vulkan steam programs x64 wow fex lua link
#   make.sh pack [dev]    all of it as a zip in wine/out: for a release, or for dev.sh (dev.zip)
set -e
cd "$(dirname "$0")"
export MSYS_NO_PATHCONV=1
SRC=${MADEIRA_SRC:-D:/dd-ios-wine/Madeira} COMMIT=fbad430 PROTON=${PROTON_SRC:-D:/dd-ios-wine/proton} PROTON_COMMIT=e78e12322b45bb31e95420a98d41e9aa13c2c07f IMAGE=droiddeck-ios-wine VOLUME=ios-wine-work
HERE=$(cygpath -m "$PWD") SDK=$(cygpath -m "$PWD/../src/sdks/iPhoneOS16.5.sdk")
docker image inspect $IMAGE >/dev/null 2>&1 || docker build -t $IMAGE .

VALVE_WINE=957ac7cfa4f533fe995b3cccdddf9646b25f16f0 WINE_BASE=wine-11.0  # what that Proton has as its wine, and the upstream release that is based on
LUAJIT=b82d612fe6d4d9901e63cb9fb9d7ddd201b03180  # its branch v2.1 on 2026-12-24
MESA=25.0.7 MOLTENVK=v1.4.2  # the last Mesa that draws into plain memory, which is what Madeira's driver needs
if [ "$1" = sync ]; then
  docker run --rm -v $VOLUME:/work $IMAGE bash -c '
    get() { [ "$(cat $2/.version 2>/dev/null)" = "$1" ] || { rm -rf $2; mkdir -p $2; curl -sfL $1 | tar xz -C $2 --strip-components=1 --exclude="*/tests/*" && echo "$1" > $2/.version; }; }
    get https://codeload.github.com/ValveSoftware/wine/tar.gz/'$VALVE_WINE' /work/valve-wine; get https://codeload.github.com/wine-mirror/wine/tar.gz/refs/tags/'$WINE_BASE' /work/base-wine; cat /work/valve-wine/VERSION
    get https://codeload.github.com/LuaJIT/LuaJIT/tar.gz/'$LUAJIT' /work/luajit
    [ -f /work/mesa/meson.build ] || { mkdir -p /work/mesa; curl -sfL https://archive.mesa3d.org/mesa-'$MESA'.tar.xz | tar xJ -C /work/mesa --strip-components=1; }
    [ -d /work/moltenvk/MoltenVK ] || { mkdir -p /work/moltenvk; curl -sfL https://github.com/KhronosGroup/MoltenVK/releases/download/'$MOLTENVK'/MoltenVK-ios.tar | tar x -C /work/moltenvk --strip-components=1; }'
  [ "$2" = valve ] && exit
  if [ ! -d "$SRC/wine/server" ]; then
    git clone -q https://github.com/willfaust/Madeira "$SRC"
    git -C "$SRC" -c core.autocrlf=false checkout -q $COMMIT
    git -C "$SRC" -c core.autocrlf=false submodule update --init --depth 1 wine FEX dxmt
    git -C "$SRC/FEX" -c core.autocrlf=false submodule update --init --depth 1 --recursive External/{fmt,jemalloc_glibc,range-v3,rpmalloc,unordered_dense,vixl,xxhash,zydis} Source/Common/cpp-optparse
    git -C "$SRC/dxmt" -c core.autocrlf=false submodule update --init --depth 1 include/native/directx
  fi
  if [ ! -d "$PROTON/lsteamclient" ]; then  # only the two parts that connect a Windows game to Steam
    git init -q "$PROTON"; git -C "$PROTON" config core.autocrlf false
    git -C "$PROTON" fetch -q --depth 1 --filter=blob:none https://github.com/ValveSoftware/Proton $PROTON_COMMIT
    git -C "$PROTON" checkout -q FETCH_HEAD -- lsteamclient steam_helper LICENSE LICENSE.proton
  fi
  docker run --rm -v $VOLUME:/work -v "$SRC:/from:ro" -v "$PROTON:/proton:ro" -v "$SDK:/sdk:ro" $IMAGE bash -c '
    mkdir -p /work/Madeira /work/sdk /work/proton && cp -ru /proton/lsteamclient /proton/steam_helper /proton/LICENSE* /work/proton/ && tar -C /from -cf - . | tar -C /work/Madeira -xf - && tar -C /sdk -cf - . | tar -C /work/sdk -xf - && du -sh /work/Madeira /work/sdk'
  exit
fi
mkdir -p out
# What is built stays in a volume of its own, and comes out as one zip: Microsoft Defender mistakes some of these files for malware, and deletes them while they are being built.
BCDEC=80859ed3b7afb1c527a2a99d70c61457bea72d0c BCDEC_SHA=134520764d96f70a27db814173616c89ad85db95fbd3328417c7a8c77e7ca189  # unpacks BC (textures.h)
docker run --rm -v $VOLUME:/work -v "$HERE:/ours" -v $VOLUME-out:/ours/out -v "$HERE/out:/to" -v "$HERE/../app:/app" -v "$SRC/app/Madeira:/madeira:ro" $IMAGE bash -c '
  cd /ours/out && sum() { echo "'$BCDEC_SHA' *bcdec.h" | sha256sum -c --status 2> /dev/null; }
  sum || { curl -sfL -o bcdec.h https://raw.githubusercontent.com/iOrange/bcdec/'$BCDEC'/bcdec.h && sum; } || exit
  [ -s cacert.pem ] || curl -sfL -o cacert.pem https://curl.se/ca/cacert.pem || exit  # whom Mozilla trusts: an iPhone shows its own list to no app
  bash /ours/inside.sh "$@"' - "$@"
