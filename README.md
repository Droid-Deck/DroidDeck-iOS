# DroidDeck for iOS

Runs Steam on an iPhone without a jailbreak, as DroidDeck does on Android. Research project, private for now.

Valve's own **Mac client** (arm64) runs inside one iOS app, from the files Valve publishes. They are downloaded from Valve on the
phone, checked against Valve's hashes, and never changed on disk. Nothing of Valve's is in this repository.

## What works (iPhone 15 Plus, iOS 18.6.2, free Apple ID)

- Sign-in, library, store and Big Picture mode, drawn by Valve's Chromium on the GPU: 61 fps idle, 59-60 fps scrolling, about 1 s to start.
- Steam updates: the app reads Valve's published list, downloads what changed, and uses it from the next start. A version that never drew
  a page is not used again. Checked with a real update, 1797451042 to 1797911173.
- Steam Play: `steam_dev.cfg` with Valve's own `@sSteamCmdForcePlatformType linux` turns on compatibility tools. No code is patched.

Not yet: starting a game. iOS apps cannot start other programs, so the launch has to run inside the app.

## How it works

| Part | File |
|---|---|
| Small signed app. Makes dyld accept files from memory, then loads `Documents/dev/app.dylib`, which is unsigned | `macprobe/shell.m` |
| Loads Valve's libraries: load commands are adjusted in memory only | `macprobe/ValveLoad.m` |
| Downloads and updates Steam | `macprobe/ValveUpdate.m` |
| Starts Steam, takes the place of the Mac start program | `macprobe/main-lib.m` |
| Mac-only functions and classes that iOS lacks | `macprobe/Mac*.m`, `Sdl*.m`, `genstubs.py` |
| Chromium's pages on screen, touch and windows | `macprobe/CefHost.m` |
| Chromium's Mac graphics library on the iPhone's GPU | `macprobe/MetalFix.m` |

The app needs JIT, which the PC unlocks at each start (`jit_enable.py`).

## Working on it

```sh
bash macprobe/build-shell.sh   # the signed shell; install it once with any sideloading tool
bash dev.sh                    # build, copy over USB, start with JIT, show the log (about 20 s, no signing)
bash dev.sh run                # start again
```

`dev.sh` needs LLVM, an iPhoneOS SDK in `src/sdks`, CEF's headers in `cef-src`, ANGLE's shader source in `angle-src/shaders`, and
pymobiledevice3 in `venv`. Other tools: `crash.sh` (newest crash report), `pshot.sh` (screenshot), `cdp.py` (run JavaScript in a Steam
page), `scfind.py` and `objcfn.py` (read Valve's libraries). `Documents/leaks.txt` turns on the leak finder.

`macport.py`, `macprobe/convert*.sh`, `main-ui.m`, `main-qr.m`, `steamui-host/` and the `*steam-start*`/`lr-*` scripts are earlier approaches
(converted libraries, WebKit pages, the Linux client under emulation), kept for reference.

## License

GPL-3.0, like DroidDeck.
