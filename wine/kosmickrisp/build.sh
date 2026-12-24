#!/bin/bash
# Mesa's Vulkan driver on Metal 4, KosmicKrisp, for iOS 26 (see Vulkan.m). Its own iPhone SDK, because 16.5 knows no Metal 4. Runs in the container.
set -e
MESA=26.3.3 MESA_SHA=36d5dd6f96244ceb3ab27e93cd20da63c8c57800151d032955d4d7adc81df025
SDK=27.3 SDK_SHA=9fc238e579d82ed826750933a087374ded4753c15fa98039d50371d1fe6058e3
W=/work/kosmickrisp M=/work/Madeira/build/mesa-ios
mkdir -p $W; cd $W
get() { is "$1" "$3" || { curl -sfL -o "$1" "$2" && is "$1" "$3"; } || { echo "$2: not what it was"; exit 1; }; }
is() { echo "$2 *$1" | sha256sum -c --status 2> /dev/null; }
if [ "$(cat sdk/.version 2> /dev/null)" != $SDK ]; then
  get sdk.zip https://github.com/xybp888/iOS-SDKs/releases/download/iOS$SDK-SDKs/iPhoneOS$SDK.sdk.zip $SDK_SHA
  rm -rf sdk iPhoneOS$SDK.sdk; unzip -q sdk.zip; mv iPhoneOS$SDK.sdk sdk
  python3 /ours/kosmickrisp/sdk.py sdk
  echo $SDK > sdk/.version; rm -rf build-ios
fi
# Unpacked again when a patch changes. The tools that run here (build-native, host-tools) stay.
PATCHES="$M/patches/kosmickrisp-ios-000[1-3]*.patch /ours/kosmickrisp/*.patch"
now=$(cat $PATCHES "$0" | sha256sum | cut -c1-16)
if [ "$(cat mesa/.version 2> /dev/null)" != $now ]; then
  get mesa.tar.xz https://archive.mesa3d.org/mesa-$MESA.tar.xz $MESA_SHA
  rm -rf mesa build-ios; mkdir mesa; tar xJf mesa.tar.xz -C mesa --strip-components=1 --no-same-owner
  for p in $PATCHES; do patch -s -d mesa -p1 < $p; done
  # What strip would do afterwards leaves a file that iOS does not load
  sed -i "s|'-framework', 'CoreGraphics', '-lobjc'|&, '-Wl,-x', '-Wl,-adhoc_codesign', '-Wl,-install_name,@rpath/libvulkan_kosmickrisp.dylib'|" mesa/src/kosmickrisp/vulkan/meson.build
  grep -q adhoc_codesign mesa/src/kosmickrisp/vulkan/meson.build
  echo $now > mesa/.version
fi
sed -e '/^for p in .*patches/,/^done/d' -e 's,^R=.*,R=/work/Madeira,' -e '/^mkdir -p "$OUT"/,$d' $M/build-kosmickrisp.sh > build.sh
IPHONE_SDK=$W/sdk IPHONE_MIN=26.0 PATH=/opt/meson/bin:$PATH KK_WORK=$W KK_MESA_SRC=$W/mesa KK_LLVM_CONFIG=/usr/bin/llvm-config-19 \
  bash build.sh > build.log 2>&1 || { grep -E 'error|ERROR|FAILED' -A3 build.log | head -30; tail -3 build.log; exit 1; }
cp build-ios/src/kosmickrisp/vulkan/libvulkan_kosmickrisp.dylib /ours/out/
ls -la /ours/out/libvulkan_kosmickrisp.dylib
