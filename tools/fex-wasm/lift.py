"""Build the native FEX frontend test with the FEX source tree from Madeira."""
import argparse
import hashlib
import json
from pathlib import Path
import shlex
import subprocess

here = Path(__file__).resolve().parent


def run(*args):
    subprocess.run(args, check=True)


def proton_helper(source, out, header):
    steam = (source / "steam_helper/steam.c").read_bytes().replace(b"\r\n", b"\n")
    if hashlib.sha256(steam).hexdigest() != "fad4b25198827b58c4e2d143a5cade4372bef918947789fa8b51ed6230e2d23d":
        raise ValueError("Expected steam_helper from Proton e78e123")
    start = steam.index(b"static WCHAR *strchrW(")
    stop = steam.index(b"\n}", start) + 2
    (out / "Proton-helper-LICENSE.txt").write_bytes(steam[:steam.index(b"*/") + 2])
    code = b"#define NULL ((void*)0)\ntypedef unsigned short WCHAR;\n__attribute__((used))\n" + steam[start:stop]
    obj = out / "steam.obj"
    subprocess.run(["clang-18", "-target", "x86_64-w64-mingw32", "-Oz", "-x", "c", "-c", "-", "-o", obj],
                   input=code, check=True)
    binary = out / "steam.bin"
    run("objcopy", "-O", "binary", "-j", ".text", obj, binary)
    data = binary.read_bytes()
    if hashlib.sha256(data).hexdigest() != "3c41f8106789671d9395e216075b981cd86f5c4a8e57e0ffc12667f8262ceb45":
        raise ValueError("Unexpected steam_helper code generation")
    print("#define PROTON_HELPER 1", file=header)
    print("alignas(4096) static const uint8_t helper[4096] = {", ",".join(map(str, data)), "};", file=header)


def wine_call(out, header, heap=False):
    name = "wine-heap" if heap else "wine-call"
    obj = out / (name + ".obj")
    exe = out / (name + ".exe")
    flags = ["-DWINE_HEAP", "-fpatchable-function-entry=16,16", "-fno-optimize-sibling-calls"] if heap else []
    run("clang-18", "-target", "x86_64-w64-mingw32", "-O2", *flags, "-c", here / "wine-call.c", "-o", obj)
    run("lld-link-18", "-entry:entry", "-subsystem:console", "-timestamp:0", "-out:" + str(exe),
        obj, "/usr/x86_64-w64-mingw32/lib/libntdll.a")
    data = exe.read_bytes()
    pin = ("f6c7b9f0466ca29f559d2d389ea9259a5fe15e3ee9faffe7a2e4eb1aa55586c8" if heap else
           "ba6bf2c75f4253bab27bea52c6767932d42702aa371ed311557017e3b1597493")
    if hashlib.sha256(data).hexdigest() != pin:
        raise ValueError(f"Unexpected {name}.exe layout")
    if not heap:
        print("alignas(4096) static const uint8_t guest[4096] = {", ",".join(map(str, data)), "};", file=header)


def kernels(out, proton):
    with (out / "kernels.h").open("w") as header:
        (out / "Proton-helper-LICENSE.txt").unlink(missing_ok=True)
        (out / "wine-call.exe").unlink(missing_ok=True)
        (out / "wine-heap.exe").unlink(missing_ok=True)
        if proton:
            proton_helper(proton, out, header)
            wine_call(out, header)
            wine_call(out, header, heap=True)
        for name, flags in (("kernel", []), ("variant", ["-DVARIANT"])):
            obj = out / (name + ".o")
            run("gcc", "-c", "-DFEX_LIFT", *flags, here / "kernel.S", "-o", obj)
            symbols = subprocess.check_output(["nm", "-n", obj], text=True)
            size, = (int(s.split()[0], 16) for s in symbols.splitlines() if s.endswith(" kernel_end"))
            binary = out / (name + ".bin")
            run("objcopy", "-O", "binary", "-j", ".rodata", obj, binary)
            data = binary.read_bytes()
            if not 0 < size < 4096 or len(data) != 4096:
                raise ValueError("Expected one page per kernel")
            print(f"constexpr size_t {name}_size = {size};", file=header)
            print(f"alignas(4096) static const uint8_t {name}[4096] = {{",
                  ",".join(map(str, data[:size])), "};", file=header)


def build(source, out, sdk, libcxx, proton):
    if not (source / "FEXCore/Source/Interface/Core/Core.cpp").is_file():
        raise ValueError("Expected the root of the FEX submodule")
    out.mkdir(parents=True, exist_ok=True)
    # Madeira's Linux allocator calls InitializeAllocator without including its declaration.
    header = source / "FEXCore/Source/Utils/Allocator.h"
    flags = "-include" + shlex.quote(str(header))
    platform = ["-DENABLE_X86_HOST_DEBUG=ON"]
    if sdk:
        flags = "-nostdinc++ -isystem " + shlex.quote(str(libcxx)) + " " + flags
        platform = ["-DCMAKE_SYSTEM_NAME=iOS", "-DCMAKE_SYSTEM_PROCESSOR=arm64",
                    f"-DCMAKE_OSX_SYSROOT={sdk}", "-DCMAKE_OSX_ARCHITECTURES=arm64",
                    "-DCMAKE_OSX_DEPLOYMENT_TARGET=17.0", "-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY",
                    "-DCMAKE_AR=/usr/bin/llvm-ar-14", "-DCMAKE_RANLIB=/usr/bin/llvm-ranlib-14",
                    "-DCMAKE_C_COMPILER_TARGET=arm64-apple-ios17.0", "-DCMAKE_CXX_COMPILER_TARGET=arm64-apple-ios17.0",
                    "-DBUILD_THUNKS=OFF", "-DTUNE_CPU=cortex-a78"]
    run("cmake", "-S", source, "-B", out, "-G", "Ninja", *platform,
        "-DCMAKE_C_COMPILER=clang-18", "-DCMAKE_CXX_COMPILER=clang++-18",
        "-DBUILD_TESTING=OFF", "-DBUILD_FEXCONFIG=OFF", "-DENABLE_GUEST_WINDOW=ON",
        "-DBUILD_FEX_LINUX_TESTS=OFF", "-DENABLE_FEX_ALLOCATOR=OFF", "-DENABLE_ASSERTIONS=OFF",
        "-DENABLE_LTO=OFF", "-DENABLE_CCACHE=OFF", "-DCMAKE_EXPORT_COMPILE_COMMANDS=ON",
        "-DCMAKE_DISABLE_FIND_PACKAGE_fmt=ON", "-DCMAKE_DISABLE_FIND_PACKAGE_range-v3=ON",
        "-DCMAKE_DISABLE_FIND_PACKAGE_unordered_dense=ON", "-DCMAKE_BUILD_TYPE=Release",
        "-DCMAKE_CXX_FLAGS=" + flags,
        "-DCMAKE_CXX_FLAGS_RELEASE=-O1 -DNDEBUG" + ("" if sdk else " -ffunction-sections -fdata-sections"))
    run("ninja", "-C", out, "-j5", "FEXCore", "FEXCore_Base", "JemallocLibs",
        "fmt", "cephes_128bit", "softfloat_3e", "xxhash")
    commands = json.loads((out / "compile_commands.json").read_text())
    cmd = next(c["command"] for c in commands if c["file"].endswith("/Interface/Core/Core.cpp"))
    flags = shlex.split(cmd)
    kernels(out, proton)
    run(*flags[:flags.index("-o")], "-I", out, "-c", here / "lift.cpp", "-o", out / "lift.o")
    libraries = [out / "FEXCore/Source" / ("lib" + name + ".a")
                 for name in ("FEXCore", "FEXCore_Base", "JemallocLibs")]
    for name in ("fmt", "cephes_128bit", "softfloat_3e", "xxhash"):
        lib, = (out / "External").rglob("lib" + name + ".a")
        libraries.append(lib)
    if sdk:
        stubs = out / "stubs"
        (stubs / "usr/lib").mkdir(parents=True, exist_ok=True)
        for name in ("libSystem.tbd", "libc++.tbd", "libc++abi.tbd"):
            path = Path("usr/lib") / name
            # LLVM 18 cannot parse the additional arm64e.x1 target in SDK 27.
            (stubs / path).write_text((sdk / path).read_text().replace(", arm64e.x1-ios", ""))
        run("ld64.lld-18", "-arch", "arm64", "-platform_version", "ios", "17.0", "17.0",
            "-syslibroot", stubs, "-dylib", "-dead_strip", "-install_name", "@rpath/FEXLift.dylib",
            "-exported_symbol", "_fex_lift", "-exported_symbol", "_fex_lift_section", "-exported_symbol", "_fex_lift_x86",
            "-o", out / "FEXLift.dylib", out / "lift.o",
            *libraries, "-lc++", "-lSystem")
        return
    run("clang++-18", "-o", out / "lift", out / "lift.o",
        "-Wl,--gc-sections,--start-group", *libraries, "-Wl,--end-group", "-lpthread", "-ldl", "-latomic")
    run("node", here / "test.mjs", "--lift", out, *(["--proton"] if proton else []))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--ios-sdk", type=Path)
    parser.add_argument("--proton", type=Path)
    parser.add_argument("--libcxx", type=Path, default=Path("/usr/lib/llvm-20/include/c++/v1"))
    args = parser.parse_args()
    build(args.source.resolve(), args.out.resolve(), args.ios_sdk and args.ios_sdk.resolve(), args.libcxx.resolve(), args.proton)
