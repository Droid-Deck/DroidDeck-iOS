# DroidDeck for iOS

[![Opening the app, playing Thumper from Steam and quitting it from Steam's menu](docs/demo.webp)](docs/demo.mp4)

<sub>Recorded on an iPhone 15 Plus, with waits cut short. A PC unlocked the app here in place of StikDebug. [Sharper video](docs/demo.mp4)</sub>

Runs your Steam library on an iPhone, without a jailbreak and without streaming, as [DroidDeck](https://github.com/Droid-Deck/DroidDeck) does on Android.
An early version: expect rough edges.

At its first start the app downloads **Steam from Valve's servers**, checks it against Valve's hashes, and never changes it. Steam runs in
its SteamOS mode. Windows games run on the files of the Proton that Steam downloads, with Wine's lower half, FEX and DXMT built for the iPhone and its
GPU. Both 64-bit and 32-bit games work. Nothing of Valve's is in this repository or in the app.

## Installing

For the experimental local build that starts Steam without a debugger and runs Peggle Deluxe or small x86-64 console programs, see
[Steam without a JIT unlock](docs/signed-steam.md). The standard build below still needs the unlock for Windows games.

You need an iPhone or iPad with **iOS 26 or later** and an A15 chip or newer, about 2 GB of free space, and a free Apple ID. It is developed on an
iPhone 15 Plus with iOS 27.3.1; no other device or version has been tried here yet.

1. Get `DroidDeck.ipa` from the [releases](https://github.com/Droid-Deck/DroidDeck-iOS/releases) and install it with a sideloading tool such as
   [iloader](https://github.com/nab138/iloader) or SideStore. With a free Apple ID it has to be renewed every 7 days. Games need the app to have Apple's
   "Increased Memory Limit" right. iloader gives it; without it the app says that games can't run, and on an iPhone with less memory Steam may not start either.
   Inside LiveContainer the app doesn't start.
   If the tool asks what to do with the app's extension, keep it: that is what unlocks the app.
2. Open DroidDeck. It downloads Steam and then guides you through what unlocks it, because iOS lets an app run code it downloaded only when a debugger has
   approved that code. From iOS 27 on the app does this itself, at every start:
   - Pair it with the iPhone once: Settings, Privacy & Security, Developer Mode, "Pair with DroidDeck".
   - Install [Clash Mi](https://apps.apple.com/app/clash-mi/id6744321968), a free VPN app, and connect it with the profile that DroidDeck gives it. iOS
     accepts a debugger only from outside the iPhone, and this VPN leads from the iPhone to itself. It has to be on whenever Steam starts.
3. Tap Start Steam. The same screen has the options, such as starting Steam as soon as the app opens.

   On iOS 26, or if you prefer it, [StikDebug](https://github.com/StikDebug/StikDebug) unlocks the app instead; set it up as it explains. Start DroidDeck from
   its own icon, not from StikDebug's list, and choose no script for it there: the app brings its own. Other stores' ways to turn on JIT are not known to work.

If the app or a game can't start, it says so. "Share the log" there has what an [issue](https://github.com/Droid-Deck/DroidDeck-iOS/issues) needs.
Your Steam login name and number are taken out of it.
After a crash with no such message, open DroidDeck again and press Share under Help before you start Steam. If the whole app closed, add the newest report
that starts with `DroidDeck-` from Settings > Privacy & Security > Analytics & Improvements > Analytics Data.

Windows games that are not from Steam: "Add a game" on the same screen copies a game's folder from the Files app, which also shows connected drives. The game
is in your Steam library at the next start, and "Remove" deletes it again.

Use a controller, or the on-screen one: tap the controller button in the corner to show or hide it, and hold it for its settings. Steam sees the
on-screen one as a Steam Deck's controls and a real one as what it is, up to four together. A real controller is player 1 before the on-screen one.
In a game, STEAM and "..." open Steam's menus over it, as on a Steam Deck: resume or quit from there.

Steam Input works as on a Steam Deck too: every game has its layout, which you can change in Steam, and a game made for a mouse and keyboard gets them from
the controller. Steam's pages and games also take touches, and Steam's own keyboard opens for typing, also over a game: hold STEAM and press X, as on a Steam Deck. A keyboard
that is connected to the iPhone or iPad works too: games get its keys, and Steam's pages what they type on a US keyboard.

The Performance tab of the "..." menu does what it does on SteamOS, for all games or for one: frame limit, scaling mode and filter, sharpness, and the
performance overlay, which is [MangoHud](https://github.com/flightlessmango/MangoHud) itself. An iPhone tells no app its temperatures, clock speeds and watts, so
these are missing in it. "Allow Tearing" changes nothing, because iOS never shows half a picture, and there is no HDR. A game's resolution is in its
properties, and night mode in the quick settings.

| | |
|---|---|
| ![MangoHud over Castle Crashers](docs/mangohud.webp) MangoHud at its fullest level | ![The Performance tab over Stardew Valley](docs/performance.webp) The Performance tab |
| ![Geometry Wars held at 30 fps by its own profile](docs/profile.webp) A profile for one game, here with 30 fps | ![Steam's menu over a blurred game](docs/steam-menu.webp) Steam's menu over a game |

## How it works

iOS apps cannot start other programs, so Steam, Chromium, Wine and the game all run inside the one app.

| Part | File |
|---|---|
| First start: downloads, unlocking | `app/Setup.m` |
| Unlocks the app: pairing, and the helper, a process of its own that connects to the iPhone's debug service; the script for StikDebug | `app/Unlock.m`, `unlock/`, `app/unlock.js` |
| The signed program: has code approved, and makes iOS load libraries that are not signed for the phone | `app/shell.m` |
| Downloads and updates Steam from Valve | `app/ValveUpdate.m` |
| Loads Valve's Mac libraries; what differs from iOS is adjusted in memory only | `app/ValveLoad.m` |
| Mac functions and classes that iOS lacks | `app/Mac*.m`, `app/Sdl*.m`, `app/genstubs.py` |
| Steam's pages on screen, touch, and Chromium's graphics on the iPhone's GPU | `app/CefHost.m`, `app/MetalFix.m` |
| Controllers, on-screen controls, and the Steam Deck controller that Steam sees | `app/Controls.m`, `app/DeckPad.m` |
| Real controllers for Steam: SDL's own code, which Steam has on every system | `app/sdl/` |
| Names of files that differ in upper and lower case, which are the same to a Mac | `app/MacFiles.m` |
| Steam Input: the controller, mouse and keyboard that Steam makes for a game | `app/SteamInput.m` |
| Steam's virtual controller as Windows games find it, with the devices and names that Proton gives it | `wine/xbox_pad.py`, `wine/xbox_pad.h` |
| Steam Play: starts Windows games for Steam | `app/Games.m`, `wine/Windows.m`, `wine/GameWindow.m` |
| The compositor, by the rules of SteamOS's [gamescope](https://github.com/ValveSoftware/gamescope): frame limit, scaling, blur, night mode, and what is over what | `app/steam-gamescope.js`, `app/Gamescope.m`, `wine/Gamescope.m` |
| MangoHud, built from its own source, with the iPhone's numbers | `app/mangohud/` |
| Builds Wine for the iPhone, without a Mac | `wine/` |

Everything outside the signed program has to be approved by the debugger before it runs. The app asks for that with the same requests as StikDebug's own
scripts, plus one that copies approved code. Once Steam has drawn its first page the debugger lets go; approved code keeps running.

Wine, FEX and DXMT come from [Madeira](https://github.com/willfaust/Madeira), which made them work in one iOS process, with parts of Valve's
[Proton](https://github.com/ValveSoftware/Proton) on top. `wine/make.sh` has the exact versions. A game gets Proton's own Windows files as Steam
downloaded them, except those in `wine/ours.txt`, which are tied to the lower half and come from this build, and those in `wine/without.txt`, which need
a Linux program that is not here. Its Windows folder begins as a copy of Proton's too, under the same path and user as on a Steam Deck, so Steam finds the
saves for its cloud. Valve's fixes for single games, and what `PROTON_...` in a game's launch options changes, are read from Proton's own script.
Direct3D 9 to 11 go through DXMT to Metal. Direct3D 12 is Proton's own vkd3d-proton on KosmicKrisp, [Mesa](https://mesa3d.org)'s Vulkan driver for
Metal 4 (iOS 26, A14 or newer), which games that use Vulkan get too. OpenGL goes through Mesa and [MoltenVK](https://github.com/KhronosGroup/MoltenVK).

## Building

`build.sh` makes `build/DroidDeck.ipa`, unsigned. It works on a Mac with Xcode, and elsewhere with LLVM and an iPhoneOS SDK in `src/sdks`. It needs Rust with
the target `aarch64-apple-ios`. GitHub Actions builds it for every push; a tag such as `v0.1.0` makes a release.

`wine/make.sh` builds Wine in Docker and packs our part of it. The zip goes into a release named after it, where the app downloads it
when it is set up, and `app/windows-pack.json`, which says where it is and what its hash is, into a commit.

```sh
bash wine/make.sh sync                                                          # once: the sources
bash wine/make.sh setup headers libs server ntdll win32u dlls llvm dxmt mesa vulkan steam programs x64 wow fex lua link
bash wine/make.sh pack
```

## Working on it

With an iPhone on USB, `dev.sh` signs and installs the app, and after that replaces its code without signing it again (about 20 s). It needs Rust, and
`pip install -r tools/requirements.txt` in `venv`. Put the iPhone's UDID in a file `.phone`: the tools touch no other iPhone that is connected.

```sh
bash dev.sh login      # once: sign in with an Apple ID; a free one will do
bash dev.sh install    # build, sign and install; or an IPA: bash dev.sh install DroidDeck.ipa
bash dev.sh            # build, copy, start unlocked from the PC, show the log
bash dev.sh wait       # unlock from the PC when the app is opened by its icon
bash dev.sh windows    # copy a newly built Wine
bash dev.sh clean      # back to what the app came with
```

| Tool | |
|---|---|
| `tools/install` | signs an IPA and installs it, for `dev.sh install` |
| `tools/soak.sh <times> [app ids]` | plays and quits games that many times, with memory use and crashes. Take Steam offline first (`tools/offline.js`) |
| `tools/touch.py <steps>` | touches the on-screen controls and takes screenshots, but only while the app is in front |
| `tools/stikdebug.py <app id> <script>` | starts the app with one of StikDebug's scripts, or `app/unlock.js`, on the iPhone's own debugserver |
| `tools/win.sh <seconds> <program>` | runs one Windows program without Steam |
| `tools/cdp.py <page> <file>` | runs JavaScript in one of Steam's pages |
| `tools/slog.sh`, `tools/crash.sh` | Steam's logs, newest crash report |
| `tools/stacks.py`, `tools/whereis.py` | where every thread is; which function an address belongs to |
| `tools/gaps.py <Proton's files>` | functions that Proton's Windows files want from ours and that ours lack |
| `tools/scfind.py`, `tools/objcfn.py`, `tools/findref.py`, `tools/arm.py` | read libraries |

## License

GPL-3.0, like DroidDeck. The app's helper is built on [idevice](https://github.com/jkcoxson/idevice) (MIT). The part of Wine in a release contains Wine (LGPL-2.1), FEX (MIT), DXMT, bcdec (MIT), Mesa (MIT), MoltenVK (Apache-2.0), FFmpeg (LGPL-2.1),
GnuTLS (LGPL-2.1) and Mozilla's list of certificate authorities (MPL-2.0) under their own licenses; `wine/make.sh` fetches the source of each.
`NOTICE.md` has those of MangoHud and of what comes from gamescope. Steam is Valve's and comes under Valve's terms. This project has no connection to Valve or Apple.
