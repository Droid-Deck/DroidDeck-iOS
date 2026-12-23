# Part of build.sh: MangoHud's overlay from its own source, with the libraries and versions that it names (its subprojects/*.wrap), to build/mango/*.o.
# Everything there is as published; what an iPhone needs is in prefix.h and Meter.mm.
get() {  # get <folder> <repository> <commit or tag>
  [ "$(cat build/mango/src/$1/.version 2>/dev/null)" = "$3" ] && return
  rm -rf "build/mango/src/$1"; mkdir -p "build/mango/src/$1"
  curl -fsSL "https://codeload.github.com/$2/tar.gz/$3" | tar xz -C "build/mango/src/$1" --strip-components=1 && echo "$3" > "build/mango/src/$1/.version"
}
mango() {
  local S=build/mango/src f o jobs=() cxx=("${CC[@]}")
  get mangohud flightlessmango/MangoHud b8a193674e83cfcddd69aed20b238a8641fe5f64 & jobs+=($!)
  get imgui ocornut/imgui refs/tags/v1.92.5 & jobs+=($!)
  get implot epezent/implot refs/tags/v0.17 & jobs+=($!)
  get spdlog gabime/spdlog refs/tags/v1.14.1 & jobs+=($!)
  get vulkan KhronosGroup/Vulkan-Headers refs/tags/v1.4.346 & jobs+=($!)
  get vulkan-util KhronosGroup/Vulkan-Utility-Libraries refs/tags/v1.4.346 & jobs+=($!)
  for f in "${jobs[@]}"; do wait $f || { echo "MangoHud's sources could not be fetched"; return 1; }; done
  mkdir -p build/mango/gen; [ -f build/mango/gen/version.h ] || echo '#define MANGOHUD_VERSION "b8a1936"' > build/mango/gen/version.h
  local flags=(--target=arm64-apple-ios16.0 -O2 -g0 -w -fvisibility=hidden -Iapp/mangohud -Ibuild/mango/gen -I$S/mangohud/src -I$S/mangohud/include -I$S/mangohud
    -I$S/imgui -I$S/imgui/backends -I$S/implot -I$S/spdlog/include -I$S/vulkan/include -I$S/vulkan-util/include)
  local cpp=(-x c++ -std=c++20 -DFMT_CONSTEVAL=)
  jobs=() MANGO=()
  for f in $S/mangohud/src/{hud_elements,overlay,overlay_params,font,logging,gpu,file_utils,config,blacklist}.cpp $S/mangohud/src/font_unispace.c $S/mangohud/src/mesa/util/{os_socket,os_time}.c \
           $S/imgui/{imgui,imgui_draw,imgui_tables,imgui_widgets}.cpp $S/imgui/backends/imgui_impl_metal.mm $S/implot/{implot,implot_items}.cpp app/mangohud/Meter.mm; do
    o=build/mango/$(basename $f).o; MANGO+=($o)
    [ $o -nt $f ] && [ $o -nt app/mangohud/prefix.h ] && [ $o -nt app/mangohud/build.sh ] && { [[ $f != app/* ]] || [ $o -nt app/mangohud/Meter.h ]; } && continue
    case $f in
      *.c) set -- ;;
      *.mm) set -- "${cpp[@]}" -x objective-c++ -fobjc-arc ;;
      $S/mangohud/*) set -- "${cpp[@]}" -include app/mangohud/prefix.h ;;
      *) set -- "${cpp[@]}" ;;
    esac
    { "${CC[@]}" "${flags[@]}" "$@" -c $f -o $o || { rm -f $o; false; }; } & jobs+=($!)
  done
  for f in "${jobs[@]}"; do wait $f || return 1; done
}
