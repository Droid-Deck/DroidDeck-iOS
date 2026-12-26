# Steam without a JIT unlock

The personal build adds **Start Steam without JIT** alongside the original start. It runs Valve's ARM64 client and its Chromium helper locally. It still needs app signing and installation. The normal Wine and FEX game runtime requires the regular JIT path.

Hold the controller icon at the top of Steam and choose **Windows console**. Run the bundled checksum program or pick a small x86-64 console EXE from Files. **Done** returns to Steam. The console is also available in Setup under Experimental.

## Build for one device

Use the existing [development setup](../README.md#building) with the intended iPhone in `.phone`. Use the same signing account as the installed app. The preparation step restarts DroidDeck, so finish any active game first.

1. Build and install this checkout with `bash dev.sh install`. Open it normally and let it finish downloading Steam. Existing Steam files can be reused. No unlock is needed for preparation.
2. From the repository root, run the following in Git Bash with the project virtual environment. The sample uses MinGW-w64 in WSL on Windows. On a host with MinGW-w64 on PATH omit `wsl`.

```bash
set -e
PY=./venv/Scripts/python.exe
stage=$("$PY" tools/prepare_steam.py)
wsl x86_64-w64-mingw32-gcc -Os -nostdlib -fno-asynchronous-unwind-tables \
  -fno-stack-protector -Wl,-e,entry,--no-insert-timestamp -s tools/win64-crc.c \
  -lkernel32 -o build/crc.exe
node tools/test_win64.mjs
LOCAL_SIGNED_STEAM="$stage" WIN64_SAMPLE=build/crc.exe \
  "$PY" app/pack.py build/DroidDeck-local.ipa 0.3.16
bash dev.sh install build/DroidDeck-local.ipa
```

3. Launch from the icon and select **Start Steam without JIT**. Avoid `dev.sh run` for this test because that command attaches the debugger. The signed launch refuses an attached debugger. Check `Documents/shell.log` for the launch mode, first Steam picture and Windows console exit.

The helper runs the installed app with `--prepare-steam`. It uses DroidDeck's existing loader to prepare private ARM64 copies of the libraries with iOS load commands and import bindings. The original downloads stay unchanged. The helper transfers the copies to a new ignored build directory and removes the transferred files from the device staging folder. The local packer embeds these copies under Frameworks for the installer to sign. Keep the staging folder and personal IPA private. Standard builds include no Valve code.

Preparation also compares the installed package hashes with Valve's current macOS and Linux ARM64 lists. For older staging directories, run `"$PY" tools/pin_steam.py "$stage"` with the original installation connected. If Valve has moved on and the package versions differ, prepare an updated build.

With that personal IPA installed, choose **Download Steam for use without JIT** if the matching files are missing. The iPhone downloads those specific packages from Valve and verifies their hashes. No Windows runtime update, pairing or VPN setup is required for this choice. Once available, choose **Start Steam without JIT**. Automatic start uses the last selected mode. If the signed build is unavailable it returns to setup. Steam may eventually stop serving old packages. Repeat preparation, packing and signing for new Steam binaries. The standard unlock path retains its original update mechanism.

## Experimental Windows games

The default Boxedwine Web build is `st-jit`. For a diagnostic comparison set `BOXEDWINE_TARGET=st` before packing to use its interpreter. Both targets run WebAssembly in WebKit. Keep the same storage origin when comparing builds.

Geometry Wars uses a separate WebKit origin on port 49349. Its default Steam gamepad layout maps to WASD and arrow keys for the two sticks, A for Enter, Menu or B for Escape, and a trigger or bumper for Space. This is a keyboard mapping for one controller. See [device checks](no-jit-parity.md) for gameplay limitations.

LIMBO (48000) is a launch diagnostic on port 49350. It runs its bundled DirectX installer once in that Wine environment. It reaches the loading screen but currently faults there. The native client handles the game's Steam ownership requests. The bridge does not implement Cloud file access, achievements or general callbacks.

The optional 32-bit game runtime uses [Boxedwine 26.1.1](https://github.com/danoon2/Boxedwine/releases/tag/26.1.1) and Wine 11 in WKWebView. Save `Boxedwine-26R2-Web.zip` in `build/boxed`. Run these commands after preparing Steam and before packing the signed build above, in the same shell.

```bash
wsl i686-w64-mingw32-gcc -Os -s -Wall -shared tools/webgame-steam.c -o build/lsteamclient.dll
wsl i686-w64-mingw32-gcc -Os -s -Wall tools/webgame-start.c -ladvapi32 -o build/webgame-start.exe
export LOCAL_BOXEDWINE=build/boxed/Boxedwine-26R2-Web.zip
echo "92c72598e456c97494e07a3cb82d677f665e4aae587926b7c239ad991fefbafa  $LOCAL_BOXEDWINE" | sha256sum -c -
"$PY" app/web_runtime.py "$LOCAL_BOXEDWINE"
```

Use Steam to install Peggle Deluxe (3480) or Geometry Wars: Retro Evolved (8400), then press Play in the signed client. DroidDeck mounts the installed Windows files and Valve's legacy Steam.dll in Wine. A small Win32 library relays the required Steam interfaces over loopback to the native Steam client. The game stays on the phone. WebKit compiles WebAssembly in its web content process. No debugger or JIT unlock is needed in DroidDeck. These two experimental launch profiles require the private signed build. Keep the IPA private.

### Peggle Deluxe

Use the controller icon to show the touch controls. With the default Steam layout, aim with the right stick and fire with R2. Steam opens the menu, the three dots open Quick Access, and Steam + X opens Steam's keyboard. Use Done to dismiss it. Drag on the playfield to preview the aim and lift to fire. A short tap aims and fires in one gesture.

To save, use **Menu → Main Menu → Leave**, then Quit from Peggle's main menu to let Wine finish saving before returning to Steam. Reopen **Adventure → Continue** to resume. Wine stores changes locally in WebKit's IndexedDB on port 49348. Clearing website data can remove these saves. Steam Cloud sync is unverified.

On an iPhone 15 Plus with iOS 27.3.1 and Steam 1797911173, the first shot in Adventure 1-1 scored 3,240. Reopening from Steam restored the score and nine balls. A drag aimed at a right-side orange peg brought the total to 112,510 with a free ball. Allow about a minute for Wine and the game to load after pressing Play. The blue Wine desktop appears briefly during startup.

## Tracking upstream

The packer reads the upstream web archive directly or accepts the extracted `www` directory. For a candidate release, verify the download against its own published digest and run `app/web_runtime.py` to inspect file hashes and check the JS hooks. The check catches known layout changes only. Before changing the tested version, repeat the ownership check, cold launch, profile creation, aimed shot and save restoration on device. Keep the Wine image paired with its release. The adapter lives in WebGame.m, webgame.js and the two Win32 helpers. There are no edits to Boxedwine or Wine in this path.

For FEX updates run `python tools/compare_fex.py path/to/Madeira/FEX path/to/upstream/FEX --details`. This reports source changes, without proving ABI or semantic compatibility. Madeira fbad430 pins [FEX 1dc6ed4](https://github.com/willfaust/FEX/blob/1dc6ed4932bd231df1c53dd7b8043ffdee0ac34a/FEXCore/Source/Interface/Core/Core.cpp). Its backend call is CompileCode. [FEX 1a5f14a](https://github.com/FEX-Emu/FEX/blob/1a5f14aa06f4afc078faaf7ac24455f6da3680b3/FEXCore/Source/Interface/Core/Core.cpp) uses EmitJITCode. Both select an ARM64 backend and dispatch through native entry pointers. A preload returning Wasm bytes cannot satisfy this contract.

The next experiment should capture the decoded IR before host register allocation, translate a small supported subset into an explicitly versioned format, and run a batch of blocks in WebKit with guest memory and register state in the same process as the Wasm dispatcher. Compare register, flag and memory results against native FEX with the same inputs. Reject unsupported instructions explicitly. Wine callbacks, exceptions, threads and code invalidation would still require integration. Keep the adapter separate from the existing native Wine and FEX build until those boundaries work.

## On-device FEX decoder

This optional build starts with the original x86-64 PE32+ bytes. WebKit instantiates a standalone Wasm build of [FEX's decoder](https://github.com/FEX-Emu/FEX/blob/1a5f14aa06f4afc078faaf7ac24455f6da3680b3/FEXCore/Source/Interface/Core/Frontend.cpp). The console calls it for each reachable instruction, emits a second Wasm module from those operands and provides four KERNEL32 functions. No guest IR or translated code is prepared off-device. A failed FEX decode stops the run. Builds without the decoder retain the small JS decoder.

From the repository root in WSL, use Ubuntu 24.04 with clang-18, lld-18, wasi-libc, libc++-dev-wasm32, libclang-rt-18-dev-wasm32, MinGW-w64 and Node. The source tree is read-only to the adapter and needs no FEX submodules.

To match the native build, use the FEX submodule of the Madeira checkout used by `wine/make.sh` (fbad430 pins FEX 1dc6ed4932bd231df1c53dd7b8043ffdee0ac34a). Set `FEX_SOURCE` to that directory. Without it the commands test the newer upstream snapshot.

```bash
set -e
mkdir -p build
if [ -z "${FEX_SOURCE:-}" ]; then
rev=1a5f14aa06f4afc078faaf7ac24455f6da3680b3
curl -fsSL "https://codeload.github.com/FEX-Emu/FEX/tar.gz/$rev" -o build/fex-src.tar.gz
echo '118341dbbcd03ac75a58da5e974422a5ad6c64316ff07e04125069444374cb53  build/fex-src.tar.gz' | sha256sum -c -
tar xf build/fex-src.tar.gz -C build
FEX_SOURCE="build/FEX-$rev"
fi
python3 tools/fex-wasm/decoder.py "$FEX_SOURCE" build/fex.wasm
for pair in win64-crc:crc fex-wasm/reverse:reverse; do
  x86_64-w64-mingw32-gcc -Os -nostdlib -fno-asynchronous-unwind-tables \
    -fno-stack-protector -Wl,-e,entry,--no-insert-timestamp -s "tools/${pair%:*}.c" \
    -lkernel32 -o "build/${pair#*:}.exe"
done
node tools/test_win64.mjs build/crc.exe build/fex.wasm build/reverse.exe
```

Run the same Node test on Windows for native EXE comparisons. Set `export FEX_DECODER=build/fex.wasm` in the shell running the signed build above. Keep the adjacent .LICENSE file for packaging. Open **Setup → Experimental → Windows console**. With the sample included, the first run should say **FEX**, show **CRC32 CBF43926** for `123456789` and exit 0. Transfer reverse.exe to Files separately and use **Open .exe → Choose File**. With ASCII input `123456789fex`, expect `xef987654321`.

Both ran on iPhone 15 Plus with iOS 27.3.1. The device logged 72 and 56 decoded instructions respectively, five Windows calls each, exit 0 and no debugger. Build 0.3.55 repeated these results with the Madeira-pinned FEX decoder. Input 123456789 returned CRC32 CBF43926 and 987654321. The adapter uses explicit operand tags because the two revisions number indexed addressing differently. WebKit controls Wasm compilation.

The build script extracts the upstream single-instruction methods and table declarations into a temporary translation unit. It substitutes a bounded 15-byte instruction window for FEX's VM queries, omits x87 and VEX tables and removes IR dispatch bindings. The narrow operand bridge and Wasm emitter are local. This path does not run FEX's optimization passes, Windows Wine integration or the ARM64 JIT. Test new revisions against both EXEs because the internal table layout, operand tags and method boundaries can change. Only use trusted test executables.

## Windows console support and limits

The console reads a PE32+ image and its import table, decodes reachable x86-64 instructions, and generates a WebAssembly module locally in WKWebView. WebKit manages compilation. The app never requests executable memory for the guest. This small translator is independent of the FEX IR replay experiment and supports only a subset of integer instructions and flag behavior. It assumes an image at its preferred base, a single thread and static code. Its limits include 16 MiB images, 256 decoded instructions and a million dispatches. The only Windows calls are GetStdHandle, ReadFile, WriteFile and ExitProcess. It cannot run typical Windows applications, Steam games or the Windows Steam client. Unsupported programs can fail or compute incorrect results.

The sample is compiled from [win64-crc.c](../tools/win64-crc.c) without a C runtime. It reads up to 256 UTF-8 bytes from standard input and prints CRC32 in hexadecimal. On an iPhone 15 Plus running iOS 27.3.1, Steam build 1797911173 reached signed-in Home. With Steam still open the executable returned CBF43926 for `123456789` and 5C353B05 for `Steam`, matching Windows. Each run decoded 72 instructions, made five KERNEL32 calls and exited with code zero.
