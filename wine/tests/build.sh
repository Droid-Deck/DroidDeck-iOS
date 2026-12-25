# Builds the test programs (x86_64) in the Wine build container: MSYS_NO_PATHCONV=1 docker run ... bash /ours/tests/build.sh
set -e
cd /ours/tests
: > /tmp/shaders.h
for s in fetch.comp full.vert layers.geom color.frag; do glslangValidator --quiet -V --target-env vulkan1.3 --vn ${s%.*}_${s#*.} -o /tmp/s.h $s && cat /tmp/s.h >> /tmp/shaders.h; done
/opt/llvm-mingw/bin/x86_64-w64-mingw32-clang -O1 -Wall -I/tmp -I/work/kosmickrisp/mesa/include vktest.c -o /ours/out/vktest.exe
ls -l /ours/out/vktest.exe
/opt/llvm-mingw/bin/x86_64-w64-mingw32-clang -O1 -Wall crttest.c -o /ours/out/crttest.exe
/opt/llvm-mingw/bin/x86_64-w64-mingw32-clang -O1 -Wall htmltest.c -lole32 -o /ours/out/htmltest.exe
/opt/llvm-mingw/bin/x86_64-w64-mingw32-clang -O1 -Wall pipetest.c -o /ours/out/pipetest.exe
/opt/llvm-mingw/bin/i686-w64-mingw32-clang -O1 -Wall pipetest.c -o /ours/out/pipetest32.exe
/opt/llvm-mingw/bin/x86_64-w64-mingw32-clang -O1 -Wall -municode starter.c -o /ours/out/starter.exe
