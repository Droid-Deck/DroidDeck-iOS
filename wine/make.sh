#!/usr/bin/env bash
# Builds the iPhone half of Wine in a container and copies the libraries to wine/out.
#   make.sh sync          fetch Madeira's pinned sources (GPL-3) and put them, our patches and the iPhone SDK in a Docker volume
#   make.sh sync valve    just Valve's Wine (Proton's)
#   make.sh <steps...>    run steps of inside.sh there: setup headers libs server ntdll win32u dlls llvm dxmt steam link
set -e
cd "$(dirname "$0")"
export MSYS_NO_PATHCONV=1
SRC=${MADEIRA_SRC:-D:/dd-ios-wine/Madeira} COMMIT=fbad430 PROTON=${PROTON_SRC:-D:/dd-ios-wine/proton} PROTON_COMMIT=e78e12322b45bb31e95420a98d41e9aa13c2c07f IMAGE=droiddeck-ios-wine VOLUME=ios-wine-work
HERE=$(cygpath -m "$PWD") SDK=$(cygpath -m "$PWD/../src/sdks/iPhoneOS16.5.sdk")
docker image inspect $IMAGE >/dev/null 2>&1 || docker build -t $IMAGE .

VALVE_WINE=957ac7cfa4f533fe995b3cccdddf9646b25f16f0 WINE_BASE=wine-11.0  # what that Proton has as its wine, and the upstream release that is based on
if [ "$1" = sync ]; then
  docker run --rm -v $VOLUME:/work $IMAGE bash -c '
    get() { [ "$(cat $2/.version 2>/dev/null)" = "$1" ] || { rm -rf $2; mkdir -p $2; curl -sfL $1 | tar xz -C $2 --strip-components=1 --exclude="*/tests/*" && echo "$1" > $2/.version; }; }
    get https://codeload.github.com/ValveSoftware/wine/tar.gz/'$VALVE_WINE' /work/valve-wine; get https://codeload.github.com/wine-mirror/wine/tar.gz/refs/tags/'$WINE_BASE' /work/base-wine; cat /work/valve-wine/VERSION'
  [ "$2" = valve ] && exit
  if [ ! -d "$SRC/wine/server" ]; then
    git clone -q https://github.com/willfaust/Madeira "$SRC"
    git -C "$SRC" -c core.autocrlf=false checkout -q $COMMIT
    git -C "$SRC" -c core.autocrlf=false submodule update --init --depth 1 wine FEX dxmt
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
docker run --rm -v $VOLUME:/work -v "$HERE:/ours" $IMAGE bash -c 'bash /ours/inside.sh "$@"; r=$?; cp -u /work/Madeira/app/Madeira/lib*.a /ours/out/ 2>/dev/null; exit $r' - "$@"
