# Signed Steam parity

The goal is a single installed iPhone app. Steam, input, game translation, rendering and save handling must work without a debugger or a companion computer. A development host may build, sign, install and send test input. Test the signed path with the debugger absent. Keep local Valve components and game data out of source control and public artifacts.

## Phone tests

The JIT baseline comes from the December 23–26 iOS bring-up notes. These are previous observations. Repeat on the same device and game build for performance comparisons.

| Scenario | Previous JIT observations | Signed path |
|---|---|---|
| Steam | Signed-in client with Steam Input and Steam menus | Pinned ARM64 client reached Home. Changing the client build requires signing new components. |
| Peggle Deluxe | Playable, Steam + X opens the keyboard | Stage 1-1 reached 112,510 and resumed with nine balls. Local WebKit save only. |
| Geometry Wars: Retro Evolved | Both sticks worked through DirectInput | Steam launched GeometryWars.exe. Menu and pause controls worked. Empty grid at round start on ST-JIT. |
| LIMBO | Reached the game after Steam's install script | Reached the loading screen. Guest faulted during loading at 800×600. |
| Hotline Miami | Install script, launcher and game ran | Pending |
| Portal | Reported 60 fps | Pending |
| Vampire Survivors | Unity x64 reached title with saves available | Pending |
| INSIDE, TUNIC, DREDGE | Reported 60 fps in opening scene or menus | Pending |
| Windows console | Separate diagnostic | On-device FEX decode and Wasm execution of crc.exe and reverse.exe |

## Signed setup

Build 0.3.45 used an empty test cache and treated the JIT Wine pack as missing. With no launch arguments the phone offered a direct Steam download alongside JIT setup. It fetched and verified 15 packages for 1797911173 in 309 seconds. Start Steam without JIT reached Home with the debugger absent. The existing user account, shared Steam folder and device setup were retained. A completely new installation and sign-in remain untested.

## Peggle device checks

On the development iPhone 15 Plus with iOS 27.3.1, signed Steam build 1797911173 launched the installed Windows game through WebKit and Boxedwine. The separate FEX console test does not run Peggle. The host installed the app, sent test input and collected evidence. It served no game files or translated code.

- 0.3.22 used Steam's on-screen controller layout. The right stick aimed and R2 fired. Steam and Quick Access opened over the game, and Resume returned to the board. Steam + X sent text into the profile dialog. A physical controller is still untested.
- One WebKit content process stopped during testing. Repeated menu use succeeded on a subsequent run. The cause is unknown.
- 0.3.23 hides Back to the game while the Steam keyboard is open. Use Done to dismiss it. Previously that shortcut left the keyboard active after the game exited.
- 0.3.23 returned to Play after Quit in the game. The launcher reported exit 0 after the WebKit filesystem sync callback. A second launch worked in the same Steam session.
- The local save survived installation over 0.3.22 and a relaunch with 3,240 points and nine balls. WebKit stopped during the second run's Steam menu. Exit Game returned to Play and Steam removed the process, but starting another title still prompted to close Peggle.

## Geometry Wars device checks

On the same device Steam launched app 8400 and the native client answered the legacy ownership and depot queries. The official layout provided a Steam gamepad. The browser Gamepad API alone did not reach the game. Mapping its reports to keyboard events made the D-pad, A, B and Menu work in game menus. After Play Game, the HUD and grid appeared but no ship or enemies appeared and the score stayed at zero. Pause still worked. This happened with ST-JIT, the ST interpreter and MT-JIT, including a separate ST-JIT run with audio disabled. Do not count this as playable.

## Switching games

Build 0.3.29 showed Peggle's trial prompt after Geometry Wars. The signed game library was still using initialization from the first launch. Build 0.3.30 shares the existing game's Steam library setup with the JIT path. In a single signed Steam session with the debugger absent, Geometry Wars → Peggle → Geometry Wars reached all three ownership queries without an app ID mismatch. The first two games reported exit zero via their own Quit commands. Peggle offered the same saved board. Geometry Wars still stalled on the empty grid.

## LIMBO device checks

Steam reported Cloud up to date before the test. The game runs on a separate origin (49350) with no import from the Proton prefix. Steam's script evaluator did not start. Running the game's own DirectX redistributable in that origin and selecting its shader compiler resolved an HLSL error. The game displayed its loading screen in both ST-JIT and ST, then Wine reported a read at 0x44480000 from 0x0045FBDC.

At 1280×720 the same instruction read 0x44A00000. Both addresses are the respective screen widths interpreted as IEEE 754 single-precision values. Changing the windowed setting in the archive or using Wine's built-in d3dx9_43 did not resolve the fault. The cause is unknown.

The Win32 guest uses SteamClient012 and then SteamClient010. The signed native client answered the ownership and subscription calls. Returning a Remote Storage interface does not implement its methods. No Cloud round trip has been verified.

To check the method order against a local checkout of Valve's Proton, run `python tools/check_webgame_slots.py path/to/Proton`. The check compares assigned slots with generated wrappers in `lsteamclient`. It does not test parameter layout, return values, callback delivery or game behavior.

In 0.3.44 the failure screen returned to Steam after the Wine fault. In the same session Peggle resumed its local board. A right-stick aim and R2 shot took the score to 9,000 with eight balls left. Leaving the board and quitting through Peggle's menu returned to Steam's Play button.

## Gates

- Launch installed titles from Steam Play and restore Steam when the game exits or Steam stops it. Check a second launch, background and foreground, and failure during startup.
- Check touch, controller layout switching, keyboard entry, mouse, Steam menu, quick access and resume. Verify focus returns without unintended input.
- Test local saves across relaunch and app updates. Check Steam's expected Proton paths and sync status with isolated test data before writing any existing save. A local resume alone does not validate Cloud.
- Compare cold launch time, frame pacing, memory pressure and audio on matched game scenes. Test from an ordinary icon launch with no development connection.
- Verify the regular JIT launch still works. Never silently switch to it.

## Architecture

Keep Steam and its controller layout decisions in the existing app. The signed game window participates in the same composition state machine as the native window. [Build notes](signed-steam.md) cover the separate 32-bit Wine and x86-64 console experiments. General Windows support still needs a compatible execution engine, OS calls, threads, graphics and Steam IPC.
