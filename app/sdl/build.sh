# Part of build.sh: SDL's controllers (joystick, gamepad and the events of these) from its own source, to build/sdl/*.o, for Steam to find the controllers
# that are connected to the phone. SDL's own list of its functions gives each the name SDL_..._REAL, which leaves the plain names to SdlShim.m and SdlWindows.m;
# those with "Joystick" or "Gamepad" in them and a few more get theirs back in the end. The linker leaves the rest of SDL out.
sdl() {
  local S=build/sdl/src f o jobs=()
  get $S libsdl-org/SDL refs/tags/release-3.4.22 || { echo "SDL's source could not be fetched"; return 1; }
  local flags=(--target=arm64-apple-ios16.0 -O2 -g0 -w -fobjc-arc -fvisibility=hidden -DSDL_DECLSPEC= -DSDL_BUILD_MAJOR_VERSION=3 -DSDL_BUILD_MINOR_VERSION=4 -DSDL_BUILD_MICRO_VERSION=22
    -include build/sdl/real.h -I$S/include -I$S/include/build_config -I$S/src -I$S/src/video/khronos)
  grep '^#define SDL_' $S/src/dynapi/SDL_dynapi_overrides.h > build/sdl/real.h
  SDL=()
  for f in $S/src/*.c $S/src/{atomic,cpuinfo,events,io,joystick,sensor,haptic,haptic/dummy,stdlib,thread,thread/pthread,time,time/unix,timer,timer/unix,video,video/dummy,joystick/virtual,main,misc,locale,power,filesystem,filesystem/posix,hidapi,storage,storage/generic,process,process/dummy,tray/dummy,tray,dialog,dialog/dummy,loadso/dlopen,core,core/unix,libm}/*.c \
           $S/src/{joystick/apple,sensor/coremotion,misc/ios,locale/macos,power/uikit,filesystem/cocoa}/*.m; do
    [ -f $f ] || continue
    [ $f = $S/src/joystick/SDL_joystick.c ] && f=app/sdl/joystick.c
    o=build/sdl/$(echo ${f#$S/src/} | tr / _).o; SDL+=($o)
    [ $o -nt $f ] && [ $o -nt app/sdl/build.sh ] && continue
    { "${CC[@]}" "${flags[@]}" -c $f -o $o || rm -f $o; } & jobs+=($!)
    [ ${#jobs[@]} -ge 12 ] && { wait "${jobs[@]}"; jobs=(); }
  done
  wait "${jobs[@]}"
  for f in "${SDL[@]}"; do [ -f $f ] || { echo "$f is missing"; return 1; }; done
  "${NM[@]}" -gjU "${SDL[@]}" 2>/dev/null | grep -E '^_SDL_(.*(Joystick|Gamepad).*|GUIDToString|StringToGUID|SetHint|GetHint|GetError|free|GetBooleanProperty|[GS]etLogOutputFunction)_REAL$' | sort -u > build/sdl/names.txt
  # What SDL's windows, sound and cameras would do for the events: nothing
  "${NM[@]}" -gjU "${SDL[@]}" 2>/dev/null | sort -u > build/sdl/has.txt
  "${NM[@]}" -guj "${SDL[@]}" 2>/dev/null | grep -E '^_(SDL_|UIK|yuv)' | sort -u | comm -23 - build/sdl/has.txt | sed 's/^_//; s/.*/void *&(void) { return 0; }/' > build/sdl/absent.c
  "${CC[@]}" --target=arm64-apple-ios16.0 -O1 -w -fno-builtin -fvisibility=hidden -c build/sdl/absent.c -o build/sdl/absent.o && SDL+=(build/sdl/absent.o)
  sed -E 's/^(.*)_REAL$/.globl \1\n.p2align 2\n\1: b \1_REAL/' build/sdl/names.txt > build/sdl/names.s
  "${CC[@]}" --target=arm64-apple-ios16.0 -c build/sdl/names.s -o build/sdl/names.o && SDL+=(build/sdl/names.o)
}
