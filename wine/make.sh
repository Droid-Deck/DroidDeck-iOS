#!/usr/bin/env bash
# Builds the iPhone half of Wine in a container and copies the libraries to wine/out.
#   make.sh sync          fetch Madeira's pinned sources (GPL-3) and put them, our patches and the iPhone SDK in a Docker volume
#   make.sh <steps...>    run steps of inside.sh there: setup headers libs server ntdll win32u llvm dxmt link
set -e
cd "$(dirname "$0")"
export MSYS_NO_PATHCONV=1
SRC=${MADEIRA_SRC:-D:/dd-ios-wine/Madeira} COMMIT=fbad430 IMAGE=droiddeck-ios-wine VOLUME=ios-wine-work
HERE=$(cygpath -m "$PWD") SDK=$(cygpath -m "$PWD/../src/sdks/iPhoneOS16.5.sdk")
docker image inspect $IMAGE >/dev/null 2>&1 || docker build -t $IMAGE .

if [ "$1" = sync ]; then
  if [ ! -d "$SRC/wine/server" ]; then
    git clone -q https://github.com/willfaust/Madeira "$SRC"
    git -C "$SRC" -c core.autocrlf=false checkout -q $COMMIT
    git -C "$SRC" -c core.autocrlf=false submodule update --init --depth 1 wine FEX dxmt
  fi
  docker run --rm -v $VOLUME:/work -v "$SRC:/from:ro" -v "$SDK:/sdk:ro" $IMAGE bash -c '
    mkdir -p /work/Madeira /work/sdk && tar -C /from -cf - . | tar -C /work/Madeira -xf - && tar -C /sdk -cf - . | tar -C /work/sdk -xf - && du -sh /work/Madeira /work/sdk'
  exit
fi
mkdir -p out
docker run --rm -v $VOLUME:/work -v "$HERE:/ours" $IMAGE bash -c 'bash /ours/inside.sh "$@"; r=$?; cp -u /work/Madeira/app/Madeira/lib*.a /ours/out/ 2>/dev/null; exit $r' - "$@"
