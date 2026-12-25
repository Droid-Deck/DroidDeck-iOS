#!/bin/bash
# Runs in the container (see make.sh). Builds the iPhone half of Wine: headers, wineserver, ntdll and win32u, as static libraries in app/Madeira.
#   inside.sh setup | headers | libs | server | ntdll | win32u | dlls | llvm | dxmt | mesa | vulkan | x64 | wow | fex | steam | programs | lua | link, or pack
set -e
R=/work/Madeira W=$R/wine J=$(nproc)
export JOBS=$J
ln -sfn /work/sdk /work/iPhoneOS.sdk; export IPHONE_SDK=/work/iPhoneOS.sdk  # CMake goes by the name
cd $R

setup() {
  grep -q refreshRange dxmt/src/d3d9/d3d9_buffer.hpp || bash build/dxmt-patches/apply.sh  # Madeira's own, which changes.py builds on
  python3 /ours/valve.py; python3 /ours/changes.py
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
# The names in libgnutls.a are read with nm, and only the one for the iPhone can
ntdll()  { PATH=/opt/iphone/bin:$PATH bash build/ntdll-unix/build.sh; grep -q gnutls_alert_get build/crypto-unix/gnutls_symtab_ios.c; }
win32u() { MADEIRA_MOLTENVK=1 bash build/win32u-unix/build.sh; }  # with Vulkan, see Vulkan.m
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
# Wine's Windows files that Valve's changes are in
dlls() { bash build/wine-pe/build-ntdll.sh > dlls.log 2>&1 || { grep -E 'error|\*\*\*' dlls.log | head -20; tail -3 dlls.log; return 1; }; mkdir -p /ours/out/arm64ec-windows; cp -v app/Madeira/arm64ec-windows/ntdll.dll /ours/out/arm64ec-windows/
  local f x="winegstreamer winevulkan vulkan-1 setupapi kernelbase $(python3 -c "import re; print(*eval(re.search(r'LIBRARIES = (.*)', open('/ours/valve.py').read())[1]))")"
  make -k -C $W/build-arm64ec -j$J $(for f in $x; do echo dlls/$f/arm64ec-windows/$f.dll; done) > dlls.log 2>&1 || { grep -E 'error|[*][*][*]' dlls.log | head -20; return 1; }
  for f in $x; do $R/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin/llvm-strip --strip-debug -o /ours/out/arm64ec-windows/$f.dll $W/build-arm64ec/dlls/$f/arm64ec-windows/$f.dll; done; }
# Valve's own connection between a Windows game and Steam, from Proton: lsteamclient.dll with its other half for the phone, and steam.exe.
steam() {
  local P=/work/proton B=$W/build-arm64ec
  mkdir -p $W/dlls/lsteamclient $W/programs/steam_helper
  cp -u $P/lsteamclient/*.[ch] $P/lsteamclient/*.spec $W/dlls/lsteamclient/; cp -u $P/steam_helper/*.c $W/programs/steam_helper/
  grep -v 'UNIXLIB\|\.cpp' $P/lsteamclient/Makefile.in > $W/dlls/lsteamclient/Makefile.in; cp $P/steam_helper/Makefile.in $W/programs/steam_helper/
  if ! grep -q steam_helper $W/configure; then
    sed -i -e 's,^wine_fn_config_makefile dlls/lz32 .*,wine_fn_config_makefile dlls/lsteamclient enable_lsteamclient\n&,' \
           -e 's,^wine_fn_config_makefile programs/subst .*,wine_fn_config_makefile programs/steam_helper enable_steam_helper\n&,' \
           -e 's|^ *programs/\*,\*.* arm64ec|          programs/steam_helper,*) ;;  # it must match the games\n&|' $W/configure
    grep -c 'lsteamclient\|steam_helper' $W/configure
    (cd $B && ./config.status --recheck && ./config.status) > $B/steam.log 2>&1 || { tail -20 $B/steam.log; return 1; }
  fi
  make -C $B -j$J dlls/lsteamclient/arm64ec-windows/lsteamclient.dll programs/steam_helper/arm64ec-windows/steam.exe > $B/steam.log 2>&1 || { grep -E 'error|\*\*\*' $B/steam.log | head -30; return 1; }
  local T=$R/app/Madeira/arm64ec-windows O=/work/obj-steam S="$R/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin/llvm-strip --strip-debug" f
  $S -o $T/lsteamclient.dll $B/dlls/lsteamclient/arm64ec-windows/lsteamclient.dll; $S -o $T/steam.exe $B/programs/steam_helper/arm64ec-windows/steam.exe
  # A 32-bit program's memory starts at a multiple of 4 GB here, not at 0
  grep -q ios_wow_base $P/lsteamclient/steamclient_structs.h || sed -i -e 's,^#if defined(WINE_UNIX_LIB),#if defined(__cplusplus) \&\& defined(WINE_UNIX_LIB)\nextern "C" ULONG_PTR ios_wow_base(void);\n#else\n#define ios_wow_base() 0\n#endif\n&,' \
    -e 's,return (Type)(UINT_PTR)this->value;,return this->value ? (Type)(ios_wow_base() + (UINT_PTR)this->value) : (Type)0;,' -e '/assert( (UINT64)ptr == (UINT_PTR)ptr );/d' $P/lsteamclient/steamclient_structs.h
  # Windows key numbers to a Mac's: only for the overlay, which is not here
  sed -i 's,^#error You must implement VK.*,uint32_t manual_convert_nNativeKeyCode( uint32_t win_vk ) { return 0; },' $P/lsteamclient/unix_steam_input_manual.cpp
  mkdir -p $O; rm -f $O/bad
  for f in $P/lsteamclient/*.cpp; do
    [ $O/$(basename $f).o -nt $f ] && continue
    { xcrun clang++ -arch arm64 -miphoneos-version-min=17.0 -O2 -std=c++17 -fvisibility=hidden -Wno-everything -DWINE_UNIX_LIB -D__WINESRC__ -DWINE_IOS=1 -DNOMINMAX \
        -DSTEAM_API_EXPORTS -Dprivate=public -Dprotected=public -I$P/lsteamclient -I$W/build-macos/include -I$W/include -Ddlopen=steam_dlopen -Ddlsym=steam_dlsym \
        -D__wine_unix_call_funcs=lsteamclient_unix_call_funcs -D__wine_unix_call_wow64_funcs=lsteamclient_unix_call_wow64_funcs \
        -c $f -o $O/$(basename $f).o 2> $O/$(basename $f).err || { rm -f $O/$(basename $f).o; echo "$(basename $f):"; grep -m4 error $O/$(basename $f).err; touch $O/bad; }; } &
    [ $(jobs -r | wc -l) -lt $J ] || wait -n || true
  done
  wait; [ ! -e $O/bad ] || return 1
  rm -f $O/lib.a; xcrun ar rcs $O/lib.a $O/*.o
  mkdir -p /ours/out/arm64ec-windows; cp $T/lsteamclient.dll $T/steam.exe /ours/out/arm64ec-windows/
  ls -la $T/lsteamclient.dll $T/steam.exe $O/lib.a
}
# Windows programs that installers and launchers start, as ARM64EC. Wine's build makes programs for ARM only, and in the app's sessions, which begin with an x64
# program (steam.exe), those are refused: no Windows service ran, and neither did msiexec, cmd or reg. These take the others' names in system32.
programs() {
  local B=$W/build-arm64ec S="$R/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin/llvm-strip --strip-debug" n
  local names="services svchost rpcss winedevice plugplay msiexec rundll32 regsvr32 cmd reg sc net taskkill tasklist schtasks start cscript wscript expand find findstr where timeout xcopy attrib icacls ping ipconfig certutil"
  local these=$(for n in $names; do printf 'programs/%s,*|' $n; done) line
  line="          ${these%|}) ;;  # installers and launchers start them"
  if ! grep -qF "$line" $W/configure; then
    sed -i '/# installers and launchers start them$/d' $W/configure
    sed -i "s@^ *programs/\*,\*.* arm64ec@$line\n&@" $W/configure
    sed -i 's,^enable_services=.*,enable_services=yes,; s,^enable_rpcss=.*,enable_rpcss=yes,; s,^enable_plugplay=.*,enable_plugplay=yes,' $W/configure  # those three are for the computer's own kind only otherwise
    (cd $B && ./config.status --recheck && ./config.status) > $B/programs.log 2>&1 || { tail -20 $B/programs.log; return 1; }
  fi
  make -C $B -j$J dlls/stdole2.tlb/arm64ec-windows/stdole2.tlb > $B/programs.log 2>&1 || return 1
  mkdir -p $B/dlls/stdole2.tlb/aarch64-windows; cp $B/dlls/stdole2.tlb/arm64ec-windows/stdole2.tlb $B/dlls/stdole2.tlb/aarch64-windows/  # where widl looks, for cscript
  make -C $B -j$J $(for n in $names; do echo programs/$n/arm64ec-windows/$n.exe; done) > $B/programs.log 2>&1 || { grep -E 'error|\*\*\*' $B/programs.log | head -30; return 1; }
  mkdir -p /ours/out/arm64ec-windows
  for n in $names; do $S -o /ours/out/arm64ec-windows/$n.exe $B/programs/$n/arm64ec-windows/$n.exe || return 1; done
  du -ch $(for n in $names; do echo /ours/out/arm64ec-windows/$n.exe; done) | tail -1
  # The two drivers' libraries that ask the wine server themselves: Proton's own number the requests as Proton's server does, not as ours does
  for n in ntoskrnl.exe nsiproxy.sys; do
    make -C $B -j$J dlls/$n/arm64ec-windows/$n > $B/programs.log 2>&1 || { grep -E 'error|\*\*\*' $B/programs.log | head -30; return 1; }
    $S -o /ours/out/arm64ec-windows/$n $B/dlls/$n/arm64ec-windows/$n || return 1
  done
}

# Direct3D's Windows half, for one kind of program: direct3d <Wine's name> <the compiler's name> <Meson's name> <where to> <Wine's build>
direct3d() {
  local T=$R/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin D=$4 f
  mkdir -p $5/tools/winebuild; ln -sf $W/build-tools/tools/winebuild/winebuild $5/tools/winebuild/winebuild
  if [ ! -f $D/build.ninja ]; then
    printf "[binaries]\nc = 'gcc'\ncpp = 'g++'\n" > /work/native.txt
    { echo "[binaries]"; for f in c:clang cpp:clang++ ar:ar strip:strip windres:windres dlltool:dlltool; do echo "${f%%:*} = '$T/$2-w64-mingw32-${f#*:}'"; done
      printf "[properties]\nneeds_exe_wrapper = true\n[host_machine]\nsystem = 'windows'\ncpu_family = '$3'\ncpu = '$2'\nendian = 'little'\n"; } > /work/$1.txt
    (cd dxmt && meson setup --cross-file /work/$1.txt --native-file /work/native.txt --buildtype release -Dwine_build_path=$5 -Dwine_builtin_dll=true $D) > dxmt-$1.log 2>&1 || { tail -20 dxmt-$1.log; return 1; }
  fi
  meson compile -C $D >> dxmt-$1.log 2>&1 || { grep -E 'error|FAILED' dxmt-$1.log | head -20; return 1; }
  mkdir -p /ours/out/$1-windows
  for f in d3d11/d3d11 dxgi/dxgi d3d10/d3d10core winemetal/winemetal d3d9/d3d9; do $T/$2-w64-mingw32-strip -o app/Madeira/$1-windows/$(basename $f).dll $D/src/$f.dll; cp app/Madeira/$1-windows/$(basename $f).dll /ours/out/$1-windows/; done
}
x64() { direct3d arm64ec arm64ec aarch64 $R/dxmt/build-pe-arm64ec $W/build-arm64ec; }
# 32-bit programs: the i386 files of ours.txt. Wine's own half and FEX's for them come with the rest.
wow() {
  local T=$R/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin B=$W/build-i386 D=$R/dxmt/build-pe-i386 TO=/ours/out/i386-windows n f
  [ -f $B/Makefile ] || { mkdir -p $B; (cd $B && ../configure --with-wine-tools=../build-tools --enable-archs=i386 --without-x --without-vulkan --without-freetype --without-gnutls --disable-tests \
    --enable-winegstreamer > configure.log 2>&1) || { tail -20 $B/configure.log; return 1; }; }
  n=$(grep -v '^#' /ours/ours.txt | tr ' ' '\n' | grep -vE '^(wow64|lib|services|steam|d3d|dxgi|winemetal|madeira|winevulkan|vulkan)' | sed 's/\.[^.]*$//')
  bash build/wine-i386/build.sh $n d3d9-wined3d > $B/ours.log 2>&1 || { tail -20 $B/ours.log; return 1; }  # the other Direct3D 9, for PROTON_USE_WINED3D
  direct3d i386 i686 x86 $D $B || return 1
  mkdir -p $TO
  cp app/Madeira/i386-windows/*.* $TO/
  make -C $W/build-tools -j$J dlls/wow64/aarch64-windows/wow64.dll > wow64.log 2>&1 || { tail -20 wow64.log; return 1; }  # what is between them and Wine
  mkdir -p /ours/out/aarch64-windows; $T/llvm-strip --strip-debug -o /ours/out/aarch64-windows/wow64.dll $W/build-tools/dlls/wow64/aarch64-windows/wow64.dll
  ls $TO | wc -l
}
# FEX, which translates the programs: one for 64-bit ones, one for 32-bit ones
fex() {
  local kind to name
  for kind in arm64ec wow64; do
    [ $kind = arm64ec ] && { to=arm64ec-windows name=libarm64ecfex.dll; } || { to=aarch64-windows name=libwow64fex.dll; }
    bash build/fex-$kind/build.sh > fex-$kind.log 2>&1 || { grep -E 'error|FAILED|CMake Error' -A3 fex-$kind.log | head -20; tail -3 fex-$kind.log; return 1; }
    mkdir -p /ours/out/$to; /opt/llvm-mingw/bin/llvm-strip -o /ours/out/$to/$name FEX/build-$kind/Bin/$name; ls -la /ours/out/$to/$name
  done
}
# LuaJIT for games whose own needs memory below 2 GB, which an iPhone does not have (those made with LOVE). The server maps it in the place of theirs, see
# luajit_compat.c. As Madeira builds it: with 64-bit references, and without its compiler, whose code would change under FEX all the time.
lua() {
  (cd /work/luajit/src && make clean > /dev/null && PATH=/opt/llvm-mingw/bin:$PATH make -j$J HOST_CC=cc CROSS=x86_64-w64-mingw32- TARGET_SYS=Windows BUILDMODE=dynamic \
    XCFLAGS='-DLUAJIT_DISABLE_JIT -DLUAJIT_NO_UNWIND' TARGET_SHLDFLAGS=-Wl,--no-insert-timestamp lua51.dll) > lua.log 2>&1 || { tail -20 lua.log; return 1; }
  mkdir -p /ours/out/compat/love; /opt/llvm-mingw/bin/x86_64-w64-mingw32-strip -o /ours/out/compat/love/lua51.dll /work/luajit/src/lua51.dll; ls -la /ours/out/compat/love
}
# OpenGL as a PC has it: Mesa, which makes Vulkan of it, and MoltenVK, which makes Metal of that
mesa() {
  mkdir -p venv/bin && ln -sf /usr/bin/meson /usr/bin/ninja venv/bin/
  sed -i 's,^cp "$SRC/docs/license.rst".*,true,' build/mesa-ios/build.sh
  MESA_SRC=/work/mesa MOLTENVK_SRC=/work/moltenvk/MoltenVK MESA_VENV=$PWD/venv PATH=/opt/iphone/bin:$PATH bash build/mesa-ios/build.sh > mesa.log 2>&1 || { grep -E 'error|ERROR|FAILED' -A3 mesa.log | head -30; tail -3 mesa.log; return 1; }
  ls -la app/Madeira/gl/libOSMesa.dylib  # link.sh takes its parts
}
# Vulkan as a PC has it, also for Direct3D 12
vulkan() { bash /ours/kosmickrisp/build.sh; }
. /ours/link.sh
[ "$1" = pack ] && { python3 /ours/pack.py "${@:2}"; exit; }
for step in "$@"; do echo "=== $step"; $step; done
