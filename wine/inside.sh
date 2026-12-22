#!/bin/bash
# Runs in the container (see make.sh). Builds the iPhone half of Wine: headers, wineserver, ntdll and win32u, as static libraries in app/Madeira.
#   inside.sh setup | headers | libs | server | ntdll | win32u | llvm | dxmt | link
set -e
R=/work/Madeira W=$R/wine J=$(nproc)
export JOBS=$J
ln -sfn /work/sdk /work/iPhoneOS.sdk; export IPHONE_SDK=/work/iPhoneOS.sdk  # CMake goes by the name
cd $R

setup() {
  python3 /ours/changes.py
  mkdir -p toolchains
  ln -sfn /opt/llvm-mingw toolchains/llvm-mingw-20260421-ucrt-macos-universal
  grep -q wine-opengl-done .git/droiddeck 2>/dev/null || { git -C wine apply ../patches/wine-opengl-winios.patch && echo wine-opengl-done >> .git/droiddeck; }
}
# Wine's own tools run here, the headers and config.h are for the iPhone.
headers() {
  if [ ! -f $W/build-tools/Makefile ]; then
    mkdir -p $W/build-tools; (cd $W/build-tools && ../configure --enable-archs=aarch64 --disable-tests --without-x --without-freetype --without-gnutls --without-wayland > configure.log 2>&1) || { tail -20 $W/build-tools/configure.log; return 1; }
  fi
  make -C $W/build-tools -j$J tools/all tools/widl/all tools/winebuild/all tools/wrc/all tools/wmc/all tools/winegcc/all tools/sfnt2fon/all nls/all > $W/build-tools/make.log 2>&1 || { tail -20 $W/build-tools/make.log; return 1; }
  if [ ! -f $W/build-macos/Makefile ]; then
    mkdir -p $W/build-macos; (cd $W/build-macos && ../configure --host=aarch64-apple-darwin --with-wine-tools=../build-tools --enable-archs=aarch64 --disable-tests --without-x \
      --without-freetype --without-gnutls --enable-winegstreamer CC="xcrun clang" CXX="xcrun clang++" AR="xcrun ar" RANLIB="xcrun ranlib" STRIP="xcrun strip" > configure.log 2>&1) || { tail -20 $W/build-macos/configure.log; return 1; }
  fi
  make -C $W/build-macos -j$J include/all > $W/build-macos/make.log 2>&1 || { tail -20 $W/build-macos/make.log; return 1; }
  if [ ! -f $W/build-arm64ec/Makefile ]; then
    mkdir -p $W/build-arm64ec; (cd $W/build-arm64ec && ../configure --with-wine-tools=../build-tools --enable-archs=arm64ec --without-x --disable-tests --without-freetype --without-gnutls --enable-winegstreamer > configure.log 2>&1) || { tail -20 $W/build-arm64ec/configure.log; return 1; }
  fi
  make -C $W/build-arm64ec -j$J include/dwrite.h include/dwrite_3.h > $W/build-arm64ec/make.log 2>&1 || { tail -20 $W/build-arm64ec/make.log; return 1; }
}
# Fonts, sound and video formats, encryption
libs() {
  CC=/opt/iphone/bin/clang CXX=/opt/iphone/bin/clang++ bash build/freetype-ios/build.sh > freetype.log 2>&1 || tail -15 freetype.log
  bash build/ffmpeg/build.sh > ffmpeg.log 2>&1 || tail -15 ffmpeg.log
  bash build/gnutls-ios/build.sh > gnutls.log 2>&1 || { tail -5 gnutls.log; tail -n 5 build/gnutls-ios/obj/*.log; }
  ls -la build/freetype-ios/build/*.a toolchains/*/lib/*.a
}
server() { [ -f build/wineserver/obj/libwineserver.a ] || bash build/wineserver/bootstrap-base.sh; bash build/wineserver/build.sh; }
ntdll()  { bash build/ntdll-unix/build.sh; }
win32u() { bash build/win32u-unix/build.sh; }
# Direct3D. LLVM 15 is part of its shader compiler and takes long the first time.
llvm()   {  # build/llvm-ios/build.sh, with the iPhone's compiler for the second half only
  local T=$R/toolchains B=/opt/iphone/bin
  [ -x $T/llvm-host-build/bin/llvm-tblgen ] || { bash build/llvm-ios/build.sh > llvm.log 2>&1 || [ -x $T/llvm-host-build/bin/llvm-tblgen ]; } || { tail -15 llvm.log; return 1; }
  [ -f $T/llvm-ios-build/build.ninja ] || { rm -rf $T/llvm-ios-build; cmake -G Ninja -S $T/llvm-project/llvm -B $T/llvm-ios-build -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_SYSROOT=$IPHONE_SDK -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_C_COMPILER=$B/clang -DCMAKE_CXX_COMPILER=$B/clang++ -DCMAKE_AR=$B/ar -DCMAKE_RANLIB=$B/ranlib \
    -DCMAKE_LIBTOOL=$B/libtool -DCMAKE_INSTALL_NAME_TOOL=$B/install_name_tool -DCMAKE_BUILD_TYPE=Release -DLLVM_HOST_TRIPLE=arm64-apple-ios17.0 \
    -DLLVM_DEFAULT_TARGET_TRIPLE=arm64-apple-ios17.0 -DLLVM_TARGET_ARCH=host -DLLVM_TARGETS_TO_BUILD= -DLLVM_ENABLE_PROJECTS= -DLLVM_BUILD_TOOLS=Off -DLLVM_INCLUDE_TESTS=Off \
    -DLLVM_ENABLE_ZLIB=Off -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_TABLEGEN=$T/llvm-host-build/bin/llvm-tblgen -DCMAKE_MACOSX_BUNDLE=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_ENABLE_TERMINFO=OFF -DTERMINFO_LIB=TERMINFO_LIB-NOTFOUND > llvm.log 2>&1 || { rm -f $T/llvm-ios-build/build.ninja; tail -15 llvm.log; return 1; }; }
  ninja -C $T/llvm-ios-build -j $J $(ninja -C $T/llvm-ios-build -t targets all | grep -o '^lib/libLLVM[A-Za-z0-9_]*\.a' | sort -u) >> llvm.log 2>&1 || { tail -15 llvm.log; return 1; }
  ls $T/llvm-ios-build/lib/libLLVM*.a | wc -l
}
dxmt()   { python3 /ours/shaders.py && cp /ours/include/format build/dxmt-ios/shader-headers/ && MADEIRA_ALLOW_NO_D3D12=1 bash build/dxmt-ios/build.sh; }

. /ours/link.sh
for step in "$@"; do echo "=== $step"; $step; done
