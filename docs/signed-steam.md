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

The signed client uses resources from the matching downloaded Steam build. Repeat preparation, packing and signing for new Steam binaries. The standard unlock path retains its original update mechanism. If the matching downloads have been removed, restore them or prepare another local build.

## Peggle Deluxe

The optional 32-bit game runtime uses [Boxedwine 26.1.1](https://github.com/danoon2/Boxedwine/releases/tag/26.1.1) and Wine 11 in WKWebView. Extract `Boxedwine-26R2-Web.zip` into `build/boxed`. Run these commands before the signed build above, in the same shell.

```bash
wsl i686-w64-mingw32-gcc -Os -s -Wall -shared tools/webgame-steam.c -o build/lsteamclient.dll
wsl i686-w64-mingw32-gcc -Os -s -Wall tools/webgame-start.c -ladvapi32 -o build/webgame-start.exe
export LOCAL_BOXEDWINE="$PWD/build/boxed/Boxedwine-26R2-Web-build28/www"
```

Use Steam to install Peggle Deluxe (3480), then press Play in the signed client. DroidDeck mounts the installed Windows files and Valve's legacy Steam.dll in Wine. A small Win32 library relays the required Steam interfaces over loopback to the native Steam client. The game stays on the phone. WebKit compiles WebAssembly in its web content process. No debugger or JIT unlock is needed in DroidDeck. This experimental path is specific to Peggle and requires the private signed build. Keep the IPA private.

Tap the keyboard icon on the left to enter a profile name. Tap again to hide the keys. Drag on the playfield to preview the aim and lift to fire. A short tap aims and fires in one gesture. To save, use **Menu → Main Menu → Leave** and wait for the main menu before closing with **×**. Reopen **Adventure → Continue** to resume. Wine stores changes locally in WebKit's IndexedDB on port 49348. Clearing website data can remove these saves. Steam Cloud sync is unverified.

On an iPhone 15 Plus with iOS 27.3.1 and Steam 1797911173, the first shot in Adventure 1-1 scored 3,240. Reopening from Steam restored the score and nine balls. A drag aimed at a right-side orange peg brought the total to 112,510 with a free ball. Allow about a minute for Wine and the game to load after pressing Play. The blue Wine desktop appears briefly during startup.

## Windows console support and limits

The console reads a PE32+ image and its import table, decodes reachable x86-64 instructions, and generates a WebAssembly module locally in WKWebView. WebKit manages compilation. The app never requests executable memory for the guest. This small translator is independent of the FEX IR replay experiment and supports only a subset of integer instructions and flag behavior. It assumes an image at its preferred base, a single thread and static code. Its limits include 16 MiB images, 256 decoded instructions and a million dispatches. The only Windows calls are GetStdHandle, ReadFile, WriteFile and ExitProcess. It cannot run typical Windows applications, Steam games or the Windows Steam client. Unsupported programs can fail or compute incorrect results.

The sample is compiled from [win64-crc.c](../tools/win64-crc.c) without a C runtime. It reads up to 256 UTF-8 bytes from standard input and prints CRC32 in hexadecimal. On an iPhone 15 Plus running iOS 27.3.1, Steam build 1797911173 reached signed-in Home. With Steam still open the executable returned CBF43926 for `123456789` and 5C353B05 for `Steam`, matching Windows. Each run decoded 72 instructions, made five KERNEL32 calls and exited with code zero.
