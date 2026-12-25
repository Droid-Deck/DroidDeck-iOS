# Part of inside.sh: everything together, with Madeira's own iPhone code around it, as a library for our app (out/libwindows.dylib).
link() {
  local A=app/Madeira O=/work/obj f n x
  local F=(-arch arm64 -miphoneos-version-min=17.0 -O2 -fobjc-arc -fblocks -Wno-everything -DmainBundle=windowsBundle
           -I$A -I$A/Winios -Ibuild -I$W/include -I$W/build-macos/include)
  local dx=(); if [ -f $A/libdxmt_combined.a ]; then dx=($A/libdxmt_combined.a); else F+=(-DNO_DXMT); fi
  local gl=() M=build/mesa-ios/obj V=/work/moltenvk/MoltenVK/static/MoltenVK.xcframework/ios-arm64/libMoltenVK.a
  if [ -f $M/build.ninja ]; then
    for x in $(sed -n '/^build src.gallium.targets.osmesa.libOSMesa.8.dylib/,/^$/s/^ LINK_ARGS = //p' $M/build.ninja); do case $x in src/*.a) gl+=($M/$x) ;; -Wl,-force_load) gl+=($x) ;; esac; done
    gl+=($M/src/gallium/targets/osmesa/*.p/*.o -Wl,-force_load $V '-Wl,-U,_OBJC_CLASS_$_MTLResidencySetDescriptor')  # the class is not in our SDK, and not on every iPhone
  fi
  mkdir -p $O; rm -f $O/bad $O/{Windows,GameWindow}.m.o
  for f in $A/{WineProcessBridge,WineServerBridge,IOSDisplayShim,PadOutput,PhonePointer}.m $A/{JITAllocator,PrefixExtractor,wine_stubs}.c \
           $A/Winios/*.m $A/Winios/*.c /ours/*.m; do
    n=$(basename $f); x=(); case $f in /ours/*) x=(-UmainBundle -I/work/moltenvk/MoltenVK/include) ;; *.c) x=(-fno-objc-arc) ;; esac
    [ $O/$n.o -nt $f ] && continue
    { xcrun clang "${F[@]}" "${x[@]}" -c $f -o $O/$n.o 2> $O/$n.err || { rm -f $O/$n.o; echo "$n:"; grep -m6 error $O/$n.err; touch $O/bad; }; } &
    [ $(jobs -r | wc -l) -lt $J ] || wait -n || true
  done
  wait; [ ! -e $O/bad ] || return 1
  local fw=(); for n in UIKit Foundation CoreFoundation CoreGraphics QuartzCore Metal IOSurface GameController CoreText AVFoundation AudioToolbox CoreMedia \
    CoreVideo VideoToolbox MetalFX Security SystemConfiguration CoreHaptics OpenGLES CoreMotion Network ImageIO IOKit; do fw+=(-framework $n); done
  xcrun clang -arch arm64 -miphoneos-version-min=17.0 -dynamiclib -install_name @rpath/libwindows.dylib -Wl,-adhoc_codesign -Wl,-dead_strip \
    $O/*.o /work/obj-steam/lib.a $A/lib{ntdll_unix,win32u_unix,wineserver,gnutls,hogweed,nettle,gmp,avformat,avcodec,swresample,avutil}.a "${dx[@]}" "${gl[@]}" \
    -liconv -lz -lsqlite3 -lresolv -lc++ "${fw[@]}" -Wl,--error-limit=0 -Wl,-map,$O/map -o /ours/out/libwindows.dylib 2> $O/link.err || {
      grep -oE "undefined symbol: .*" $O/link.err | sort | uniq -c | head -90; grep error $O/link.err | grep -v undefined | head -20; return 1; }
  python3 /ours/state.py $O/map /ours/out/windows.state || return 1
  ls -la /ours/out/libwindows.dylib; cp /ours/out/libwindows.dylib /to/  # for tools/stacks.py, which reads its names
}
