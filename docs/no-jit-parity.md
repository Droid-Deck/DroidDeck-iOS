# Signed Steam parity

The goal is a single installed iPhone app. Steam, input, game translation, rendering and save handling must work without a debugger or a companion computer. A development host may build, sign, install and send test input. Test the signed path with the debugger absent. Keep local Valve components and game data out of source control and public artifacts.

## Phone tests

The game results below use the earlier Boxedwine reference unless explicitly marked FEX. They do not establish FEX performance or compatibility.

The JIT baseline comes from the December 23–26 iOS bring-up notes. These are previous observations. Repeat on the same device and game build for performance comparisons.

| Scenario | Previous JIT observations | Signed path |
|---|---|---|
| Steam | Signed-in client with Steam Input and Steam menus | Pinned ARM64 client reached Home. Changing the client build requires signing new components. |
| Peggle Deluxe | Playable, Steam + X opens the keyboard | Stage 1-1 reached 112,510 and resumed with nine balls. Local WebKit save only. |
| Bug Fables | Matched baseline pending | Pending installation and Steam launch through FEX/Wasm |
| Geometry Wars: Retro Evolved | Both sticks worked through DirectInput | Steam launched GeometryWars.exe. Menu and pause controls worked. Empty grid at round start on ST-JIT. |
| LIMBO | Reached the game after Steam's install script | Reached the loading screen. Guest faulted during loading at 800×600. |
| Hotline Miami | Install script, launcher and game ran | Original reached interactive tutorial. Steamworks initialization failed. |
| Portal | Reported 60 fps | Pending |
| Vampire Survivors | Unity x64 reached title with saves available | Pending |
| INSIDE, TUNIC, DREDGE | Reported 60 fps in opening scene or menus | Pending |
| Windows console | Separate diagnostic | On-device FEX decode and Wasm execution of crc.exe and reverse.exe |

For Bug Fables, use the same game build, settings and opening area in both launch modes. Check Steam Play, movement, a timed battle input, overlay focus, save and resume, and return to Steam. Record HUD frame rate and frame times for the same traversal. Check Cloud independently if the title supports it.

## Signed setup

Build 0.3.45 used an empty test cache and treated the JIT Wine pack as missing. With no launch arguments the phone offered a direct Steam download alongside JIT setup. It fetched and verified 15 packages for 1797911173 in 309 seconds. Start Steam without JIT reached Home with the debugger absent. The existing user account, shared Steam folder and device setup were retained. A completely new installation and sign-in remain untested.

## Peggle device checks

On the development iPhone 15 Plus with iOS 27.3.1, signed Steam build 1797911173 launched the installed Windows game through WebKit and Boxedwine. The separate FEX console now reaches early startup in Peggle's 32-bit executable. Gameplay measurements below still belong to the Boxedwine reference. The host installed the app, sent test input and collected evidence. It served no game files or translated code.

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

## Hotline Miami device checks

The 565,428,387-byte archive mounted in 123 ms on 0.3.46, excluding file enumeration, checksum calculation, Wine startup and game loading. The .NET launcher failed to import mscoree.dll. In 0.3.47 Steam Play started the original executable directly. The game offered to enable Steamworks after roughly two minutes. Selecting Yes coincided with WebKit termination and Steam returned to Play. There was no matching crash report. In 0.3.48 the updated game failed to import OpenAL32.dll.

The Steam OpenAL installer fixed the missing DLL in 0.3.49. The updated game then faulted in Wine. The reference profile selects HotlineMiami_Original.exe directly when Steam starts the .NET launcher. In 0.3.50 at 1280×768, A selected Yes and started a game. The left stick moved, the right stick aimed and R2 punched. Steam Apps 005 was unavailable and the game disconnected from Steamworks. The later wrapper for its older two-argument depot query still needs in-game verification.

## Frame measurements

On 0.3.54, Steam 1797911173, iPhone 15 Plus, MangoHud level 1, both launches used the same app install. Each row covers four consecutive ten-second windows after the scene settled. Rates are total samples divided by total time. Frame times are ranges of per-window percentiles. Use the Performance menu in Steam to enable the overlay. See `Game frames` in probe.log.

| Peggle Deluxe | Path | Frames/s | Median ms | p95 ms | iOS thermal state |
|---|---|---:|---:|---:|---|
| Animated menu | JIT | 50.9 | 19.37–19.74 | 20.46–20.91 | Fair |
| Animated menu | WebKit reference | 51.6 | 18.64–19.78 | 21.92–24.00 | Nominal |
| Stage 1-1 idle | JIT | 43.5 | 22.76–22.98 | 23.82–24.13 | Fair |
| Stage 1-1 idle | WebKit reference | 28.3 | 34.16–35.80 | 40.24–41.44 | Fair |

Native counts submissions before Metal presentation. The WebKit reference counts software copies or direct WebGL flushes. A flush can occur without presentation. Neither counts distinct displayed frames. WebKit GPU work happens outside the app, so do not compare the HUD GPU percentages. Stage 1-1 had ten balls on native and eight on WebKit. The WebKit rate was about 35% lower there. Repeat with identical saves, temperature and scene before drawing conclusions. These are Boxedwine reference numbers. There is no FEX-to-Wasm game measurement yet.

## Upstream integration

Keep the WebKit game profiles as reference tests. The target is the existing Proton launch, prefix, Steam helper, lsteamclient and Wine integration with upstream FEX translating through Wasm. The FEX decoder runs separately today. The ARM64EC and WOW64 modules in `wine/inside.sh` expect native entry points and shared process memory. WebKit has its own address space. A replacement must demonstrate full FEX IR generation, guest memory access, calls into Wine, callbacks and thread state across that boundary. A decoded instruction or a replayed trace does not meet that gate.

## Gates

- Launch installed titles from Steam Play and restore Steam when the game exits or Steam stops it. Check a second launch, background and foreground, and failure during startup.
- Check touch, controller layout switching, keyboard entry, mouse, Steam menu, quick access and resume. Verify focus returns without unintended input.
- Test local saves across relaunch and app updates. Check Steam's expected Proton paths and sync status with isolated test data before writing any existing save. A local resume alone does not validate Cloud.
- Compare cold launch time, frame pacing, memory pressure and audio on matched game scenes. Test from an ordinary icon launch with no development connection.
- Verify the regular JIT launch still works. Never silently switch to it.

## Architecture

The parity target uses Madeira's FEX and the existing Proton integration. The Boxedwine measurements above describe a reference runner. They do not estimate the cost of FEX → Wasm.

On December 26, local build 0.3.57 on iPhone 15 Plus (iOS 27.3.1) loaded the signed native libwindows.dylib from pack 6a2cbeba77b7. Wine was idle and exposed both Proton lsteamclient Unix call tables. In that same process [FEXCore generated IR on device](../tools/fex-wasm/README.md) for two x86-64 functions. WebKit matched all 800 bytes across 50 cases. Both checks logged debugger 0. The console test starts no Windows process and makes no Steam calls.

Local build 0.3.59 repeated those results and ran Valve's steam_helper strchrW compiled for Win64 through the same FEXCore frontend. All 54 cases passed on device with debugger 0. The five blocks produced 62 IR records and 460 bytes of Wasm. This exercise uses one isolated function and makes no calls through the Steam tables.

Build 0.3.61 tested three [signed ARM64EC images](../tools/fex-wasm/README.md#signed-arm64ec-images) from pack 6a2cbeba77b7. On the same iPhone with debugger 0, dyld applied 8,194 verified data rebases. Wine's ntdll ran RtlCompareMemory and computed CRC32 CBF43926 for 123456789. After binding ten native ntdll imports, the original Proton lsteamclient.dll ARM64EC stub called Wine's RtlImageNtHeader on its own image and on steam.exe. Both returned the expected PE header addresses. The FEX tests still passed in the same session.

On the same phone, build 0.3.62 executed [wine-call.exe](../tools/fex-wasm/wine-call.c), a pinned x86-64 PE32+ executable importing RtlComputeCrc32. FEX lifted all eight instructions including CALL and RET. WebKit ran the caller, signed ntdll computed CBF43926 over the nine guest bytes, and the Wasm continuation returned 0 with the expected stack and return address. Native Windows returned 0 on the identical file. The signed image, Wine call and guest return logs all recorded debugger 0. The FEX console's “No guest started” refers to the idle Wine process manager. The console invokes the PE entry directly.

### Wine process and session lifecycle

Build 0.3.65 ran the [private Wine bootstrap](../tools/fex-wasm/README.md#optional-wine-process-bootstrap) with the phone's Steam-installed Proton 11.0 (ARM64) default prefix copied into a fresh temporary directory. Wine recognized the pinned Proton helper as machine 8664, ARM64EC. The server accepted the initial process and thread with status 0. Both the thread and process environment blocks were present. NtQueryInformationProcess returned the expected process environment block.

Builds 0.3.64 and 0.3.65 took control after server registration, before Wine dispatched LdrInitializeThunk. The diagnostic ran the translated wine-call.exe separately from the initial process image. The WebKit import ran on Wine's initialized thread and the guest return ended the session before the helper's entry point.

| Build | Action in the same app process | Wine session status | Cleanup | Additional open files |
|---|---|---:|---:|---:|
| 0.3.64 | Run, then run again | 0, 0 | 527 ms, 581 ms | 0, 0 |
| 0.3.65 | Close during startup, then run again | 75, 0 | 553 ms, 491 ms | 0, 0 |
| 0.3.67 | Run twice through LdrInitializeThunk | 0, 0 | 551 ms, 583 ms | 0, 0 |
| 0.3.68 | Load Steam-installed Proton API set schema | 0 | 521 ms | 0 |
| 0.3.69 | Wine kernelbase and kernel32 import fixups twice | 0, 0 | 525 ms, 594 ms | 0, 0 |
| 0.3.70 | Wine DLL process attach | 0 | 532 ms | 0 |
| 0.3.71 | Check DLL entry returns twice | 0, 0 | 587 ms, 590 ms | 0, 0 |
| 0.3.73 | C runtime attach, cancel during startup, relaunch | 0, 75, 0 | 555 ms, 537 ms, 591 ms | 0, 0, 0 |
| 0.3.76 | Attach the regular import graph and imm32 | 0 | 567 ms | 0 |
| 0.3.77 | First Proton command handler run | 0 | 571 ms | 0 |
| 0.3.78 | Two runs of Proton's no-argument path | 0, 0 | 569 ms, 502 ms | 0, 0 |
| 0.3.81 | Proton launched x86-64 child, cancel, relaunch | 0, 75, 0 | 598 ms, 567 ms, 519 ms | 0, 0, 0 |
| 0.3.86 | Proton Steam windows, signed gameclient, child, cancel, relaunch | 0, 75, 0 | 515 ms, 570 ms, 539 ms | 0, 0, 0 |
| 0.3.86 | Standalone child regression | 0 | 541 ms | 0 |
| 0.3.88 | Live signed Steam console, repeat, cancel, relaunch | 0, 0, 75, 0 | 520 ms, 566 ms, 515 ms, 537 ms | 0, 0, 0, 0 |
| 0.3.89 | Mapped child snapshot, two app starts and a repeat | 0, 0, 0 | 502 ms, 539 ms, 528 ms | -1, -1, -1 |
| 0.3.90 | Mapped snapshot inside Steam, repeat, cancel, relaunch | 0, 0, 75, 0 | 522 ms, 536 ms, 600 ms, 540 ms | 0, 0, 0, 0 |
| 0.3.91 | Two Wine imports with writable guest data, cancel, relaunch | 0, 75, 0 | 514 ms, 493 ms, 552 ms | 0, 0, 0 |
| 0.3.92 | Wine image and guest stack buffers, cancel, relaunch | 0, 75, 0 | 562 ms, 499 ms, 549 ms | 0, 0, 0 |
| 0.3.93 | Wine private heap, cancel, relaunch | 0, 75, 0 | 545 ms, 497 ms, 564 ms | 0, 0, +1 |
| 0.3.93 | Fresh app launch, heap, repeat, cancel, relaunch | 0, 0, 75, 0 | 522 ms, 552 ms, 488 ms, 594 ms | -2, 0, 0, 0 |
| 0.3.94 | Cancel with two live Wine allocations, relaunch | 75, 0 | 514 ms, 475 ms | 0, 0 |
| 0.3.95 | Entry 16 bytes into mapped code section | 0 | 514 ms | 0 |
| 0.3.96 | Translate an x86-64 callee on demand, cancel with live heap, relaunch | 75, 0 | 521 ms, 566 ms | 0, 0 |

The cancellation status 75 is local to this bootstrap. Both sessions on 0.3.65 logged debugger 0. The completed session matched all 800 kernel bytes, all 54 Proton helper cases and the CRC result. To check a private shell log, run `python tools/check_signed_wine.py <log> --cancel-relaunch`. Omit the flag for ordinary repeated launches.

Build 0.3.67 passed twice in one process with debugger 0. The signed ARM64EC ntdll entered Wine's loader with the expected TEB, initialized the heap and parameters, registered the main image and ntdll, and reached TLS and early locale initialization. Use `--loader` to check those markers. Wine logged a missing API set schema. The diagnostic hands off before the native FEX JIT would load. Kernel32 initialization and the helper entry point remain open.

Build 0.3.68 staged apisetschema.dll from the phone's Proton installation. Wine confirmed a populated PEB ApiSetMap, and the missing schema error disappeared. The FEX/Wasm tests and Wine CRC call passed with debugger 0. Use `--apiset` to require the mapping as well as the loader markers. Cleanup timings measure teardown only.

Build 0.3.69 loaded signed kernelbase.dll and kernel32.dll from the pinned ARM64EC pack. Wine's alloc_module and fixup_imports succeeded for both on two runs in one process with debugger 0. Use `--kernel` to check this step. The Wine log showed Madeira retaining public x64 export stubs. The log also reported a failed cage holdback reservation. The test does not establish address space capacity for games, coverage of every import, DLL process attach or execution of either DLL's entry point. The translated CRC test still calls ntdll.

Build 0.3.71 verified that Wine's MODULE_InitDLL called the entry points for ntdll, kernelbase and kernel32 in order and each returned success. Both sessions passed the FEX/Wasm tests with debugger 0. Check shell logs with `--attach` and add `--wine-log <madeira-log>` for the last run's DLL returns. The Windows Steam helper still needs user32, advapi32, shlwapi, shell32, msi, ole32, ucrtbase and their dependencies. The helper entry point and game performance through this path are unverified.

Build 0.3.72 stopped during C runtime startup. Build 0.3.73 ran Wine's load configuration with the early ARM64EC dispatch handlers and verified all four entry returns including ucrtbase. The shell log passed `--ucrt --cancel-relaunch` with debugger 0 throughout. All 32 ucrtbase imports in the pinned Steam helper have native redirect targets in this build. The helper still needs six other direct DLLs plus their dependencies. The test has yet to execute the helper's own calls to the runtime.

### Proton helper startup

Build 0.3.74 reached shcore, which called an x64 export thunk as ARM64 after GetProcAddress. Using Wine's ARM64EC redirect for dynamic lookups during native startup let 0.3.75 reach user32's dynamic load of imm32. That image came from disk and its auxiliary import table was read-only. The signed loader now includes imm32 and writes auxiliary slots only for the signed image undergoing import fixups. Build 0.3.76 attached 34 DLLs. Wine reported a missing forwarded export from advapi32, so the next build included cryptbase and the pack test now follows forwarders.

Build 0.3.77 used Proton's unchanged steam_helper/steam.c compiled for ARM64EC with Wine's iOS TEB access. After the translated x86-64 test returned, Wine called the signed helper's own CRT entry. Its no-argument steam_command_handler attempted steam-runtime-steam-remote and steam through Wine's Unix interface. Madeira's iOS implementation returned STATUS_NOT_SUPPORTED (0xc00000bb). Proton returned zero in this case. That status proves neither delivery to the Steam client nor game launch. A repeat run logged both forwarding attempts but lost a concurrent WebKit result line.

Build 0.3.78 logged the WebKit result before releasing Wine's thread. In both runs all 35 signed DLLs returned success during process attach, the x86-64 CRC fixture returned through FEX/Wasm, and Proton's ARM64EC entry reached both forwarding attempts with debugger 0. Both reported the same unsupported native forwarding status. Check the shell log and each run's private Madeira log with `python tools/check_signed_wine.py <shell-log> --helper --wine-log <madeira-log>`. The build test checks 6,652 ordinary imports including forwarders. It does not establish coverage of delay-loaded code.

### Wine child memory in WebKit

Build 0.3.89 removed the duplicate executable from the private bootstrap HTML. FEX lifted the child entry at Wine's image base plus 4096. WebKit imported a snapshot of the mapped 16 KiB PE, and the Wasm caller passed a pointer at base plus 8192. Wine verified the nine bytes against the child and read the original pointer for RtlComputeCrc32. The result was CBF43926. The stack, import slots and writes remain local to WebKit. Full guest memory synchronization remains open.

All three 0.3.89 runs failed the strict descriptor count check despite returning zero. That count covers the entire app. Build 0.3.90 logged descriptor type changes. On its first run a socket closed and a regular file opened. Ownership is undetermined. The next three runs had no observed type changes. All four in one live Steam process passed the strict count, Steam connection and debugger checks. Use `--mapped` with `--steam-windows --steam-log <probe.log> --wine-log <madeira-log>` to check the last mapped pointer against Wine's image base.

Build 0.3.91 transferred a 16-byte writable region in both directions. The new 20-instruction Win64 fixture wrote the first eight bytes, then called Wine's RtlFillMemory on byte nine. Wine's RtlComputeCrc32 saw the combined data in the child. Translated x86 read back the changed byte and checked it independently of the CRC. Both runs returned zero, including the relaunch after cancellation. The host test deliberately corrupted each result separately and the caller rejected each change. Use the new `--round-trip` check with the live Steam flags. This still uses a private stack and a fixed buffer in one pinned image. General Wine memory, multiple guest threads and real game launches remain open.

Build 0.3.92 on iPhone 15 Plus ran a 42-instruction Win64 caller from the live Steam console with debugger 0. Wine supplied three data sections and allocated a separate 64 KiB guest stack. The caller used RtlFillMemory and RtlComputeCrc32 on both an image buffer and a local stack buffer. Both checksums matched CBF43926. The child released the stack on each run including cancellation. The verifier's `--stack` option checks the pointer arithmetic, ordered calls and release. The bridge transfers only the requested buffers, up to 4 KiB per call. It still lacks heap mappings, general import dispatch and more than one guest thread.

Build 0.3.93 ran a 105-instruction AMD64 caller on the same phone from Steam's controller menu. The child used Wine's RtlCreateHeap, allocated 128 and 8192 bytes, filled one byte through Wine, copied data between blocks in translated code and called Wine to checksum nine bytes at offset 4088. All three CRCs matched CBF43926. Both allocations were freed and the heap destroyed on each completed run. Cancellation occurred before heap creation. SteamClient017 connected on all seven runs with debugger absent.

All seven ended at 39 open files. Both full logs failed strict process-wide descriptor equality on one session each (+1 and -2). The last three consecutive sessions in the second launch passed `--steam-windows --heap --cancel-relaunch` when checked separately. Descriptor ownership remains unresolved. These timings measure cleanup. The pinned console caller exercises six imports on one guest thread and does not measure game performance.

Build 0.3.94 exercised shutdown after both allocations succeeded. Wine destroyed the private heap with two outstanding blocks and released the guest stack before returning 75. The next session in the same Steam process completed all twelve calls. Both connected to SteamClient017 with debugger absent. For this test only, launch with `--signed-steam-windows --cancel-live-heap-once`, open the FEX IR test twice from Steam's Windows console and verify the logs with `--steam-windows --cancel-live-heap --wine-log <last-wine-log> --steam-log <probe-log>`. The one-shot flag invokes the console shutdown function before replying to WebKit.

Build 0.3.95 passed from Steam Home on iPhone 15 Plus with no debugger. Wine's transfer address and FEX's program counter both matched the image base plus 0x1010, inside a 464-byte executable section at RVA 0x1000. The same translator accepts the original entry at 0x1000 on the host. The live translator no longer embeds the heap executable or matches its bytes or instruction count. Packaging still pins the test input. The frontend still translates one bounded FEX region, with a limited IR emitter and import set.

Build 0.3.96 ran two translated functions in the same AMD64 child. From the live Steam console on iPhone 15 Plus, the entry at RVA 0x1010 called a helper at RVA 0x1190 with image, stack and heap pointers. That helper called Wine's RtlComputeCrc32 and returned to the translated caller. Each session logged one on-device FEX translation of the helper. The completed session recorded three guest calls, two functions, twelve Wine calls and three matching CRCs. Both sessions connected to SteamClient017 with debugger absent. The first cancelled after two heap allocations and the second returned zero. The host rejected a modified return address. The test still uses a pinned PE and a restricted integer calling convention. No game FPS follows from the cleanup times.

### 32-bit Peggle startup through FEX

The installed Peggle Deluxe executable is i386 with 254 imports from ten libraries. The on-device diagnostic uses the Steam controller menu and Proton helper with a neutral app ID. Steam Play, the game window, graphics, audio, controls, overlay, saves and game FPS are unverified on this route.

| Build | On-device result without debugger |
| --- | --- |
| 0.3.97 | Read Peggle from the phone and executed 12 blocks and one return. Five signed Wine calls used the AMD64 test child. Stopped at the FS read in the exception prologue. |
| 0.3.98 | Proton requested Peggle as its own i386 child. The 4 GiB window was unavailable after Steam started. |
| 0.3.99 | Reserved address space before starting Steam. The first attempt failed Wine's free address space check. With the launcher's two WoW64 placeholders enabled, the i386 child reached GetStartupInfoA twice. The repeat used the usual 3 GiB free address threshold. |
| 0.3.100 | The signed launcher set the two placeholders itself. Two consecutive runs in the same Steam process reached GetStartupInfoA without developer environment overrides. Cleanup took 537 and 545 ms with zero net open files. |

Wine mapped Peggle at guest address 0x400000 and entered the diagnostic at 0x4e9849. The session exposed the real TEB32, stack bounds and mapped image to WebKit. The code read and wrote FS:[0] in the TEB mirror. Wine's process and thread IDs matched the child in the wineserver log. FEX translated on demand and Wasm executed 14 blocks including two returns. The next import was GetStartupInfoA in the block at 0x4e9675. Stopping the probe returned 75 and released the window. Both successful startup probes ended with zero net file descriptors.

The original child diagnostic starts at the program entry before running the full 32-bit Windows loader. Only five imported operations cross to signed Wine on the child's thread. The parent kernel32 caches startup data during process attach, so calling its GetStartupInfoA directly would return the wrong process's startup information.

### Running Wine's i386 loader

Use [the phone test driver](../tools/fex-wasm/README.md#wine-loader-diagnostic) for repeated runs. It restarts the signed build, preflights the exact relative path, opens the diagnostic and checks the logs against the launched PID. A nonzero file descriptor delta fails verification even if translation advanced.

The separate `--fex-loader` diagnostic uses Wine's mapped ntdll and Madeira's initial register setup. It enters LdrInitializeThunk with a WoW64 startup frame for the game. Keep Windows API behavior in Wine, process launch in Proton and instruction decoding in FEX. The iOS adapter must eventually support coherent guest mappings, WoW64 transitions, callbacks and threading. Today WebKit has private snapshots of ntdll, PEB32, TEB32 and the startup frame. It cannot yet execute through the complete loader into the game.

On 0.3.102, Peggle Deluxe and LIMBO reached the same unsigned branch in ntdll after 14 blocks and one return without a debugger. Peggle used program entry 0x4e9849 and LIMBO used 0x9262ee. The first Peggle run closed three more descriptors than it opened. Its repeat and LIMBO had zero net change. These runs selected the executable directly under signed Steam with neutral identity. Steam Play, the overlay, Cloud and gameplay through this path remain unverified.

On 0.3.103 the driver ran all three of these paths without UI input. Each reached 0xfff79d47 after 65 blocks and three returns with zero net change in open descriptors.

| Installed file relative to Steam common | Cleanup |
|---|---:|
| `Peggle Deluxe/Peggle.exe` | 556 ms |
| `Limbo/limbo.exe` | 597 ms |
| `Geometry Wars/GeometryWars.exe` | 545 ms |

On 0.3.104 Peggle reached 188 blocks and seven returns. The first missing address was 0x312001, in Wine's debug channel table after PEB32. Cleanup reported two fewer descriptors and failed verification. The change in descriptor count remains unexplained. These timings measure teardown only.

0.3.105 includes Wine's thread debug storage, the page of channel options and startup parameters up to the environment. Peggle and LIMBO both reached 195 blocks and seven returns at 0xfff904ff (NZCVSelect UGT). Peggle cleaned up in 518 ms with zero net descriptors. LIMBO cleaned up in 608 ms with one extra descriptor and failed verification. The host's synthetic PEB with no process parameters takes a different branch and stops after 202 blocks. None of these runs completed loader initialization.

### WebKit to Wine latency

Build 0.3.106, iPhone 15 Plus, debugger absent. Run `python tools/test_loader_phone.py --bench "Peggle Deluxe/Peggle.exe"`. Native completion intervals include the trip back to WebKit and the next request. JS elapsed time covers 512 sequential messages after 20 warmups per group. Every group uses the same Wine PID query in the child before executing the loader. Batched requests resolve one export and return one checked result. These measurements do not predict frame rate.

| Child | Calls per message | Median µs/message | p95 µs/message | JS elapsed ms | Mean µs/call |
|---|---:|---:|---:|---:|---:|
| Peggle | 1 | 92.5 | 285.7 | 59 | 115.23 |
| Peggle | 16 | 85.8 | 110.9 | 45 | 5.49 |
| Peggle | 16 | 85.0 | 112.4 | 45 | 5.49 |
| Peggle | 1 | 84.7 | 117.7 | 46 | 89.84 |
| LIMBO | 1 | 93.6 | 171.3 | 59 | 115.23 |
| LIMBO | 16 | 87.7 | 140.4 | 48 | 5.86 |
| LIMBO | 16 | 85.6 | 96.8 | 45 | 5.49 |
| LIMBO | 1 | 85.5 | 111.8 | 46 | 89.84 |

Both runs stopped at the same conditional select after 195 blocks and seven returns with zero net file descriptors. The prior intermittent imbalance remains open. Crossings per frame, time blocked during rendering and paired JIT comparisons require gameplay.

### Proton Steam window thread

On the same phone, 0.3.82 registered the signed images' ARM64EC code ranges with Wine. Proton's window thread reached the first hidden window. Build 0.3.83 included the matching signed lsteamclient but failed its native library assertion. Build 0.3.86 passed the bundled Valve gameclient to Wine and ran Proton with neutral app ID 0. Both hidden windows appeared in the Wine trace. All 36 DLLs attached, with 6,696 imports and no pooled slots. The Win64 child passed, cancelled and passed in one process with debugger 0. The console was outside Steam, and the registry connection and config directory creation failed. No game session, overlay or cloud sync was established by this check.

Build 0.3.87 created the missing Steam prefix directory. The signed Steam controller menu could run the fixture while Steam was live. The first run left two extra files open and the next left zero. Proton still reported a failed registry connection. Build 0.3.88 reused the launcher's gameclient and applied the neutral app ID and current process number before starting Wine. SteamClient017 returned a pipe and connected to the global user on all four attempts. The Wine logs no longer reported a registry connection or Steam file setup failure. VR initialization skipped the missing vrclient. The fixture ran from the console with Steam open. A real game launched via Play with its own ID remains untested on this backend.

### Proton launching an x86-64 child

Build 0.3.79 inherited Madeira's fallback Thumper identity and stopped on Steam window thread startup. The standalone fixture uses Madeira's no-identity option from 0.3.80 onward. That build passed once, then mistook a new session for a child because the parent PEB pointer survived teardown. Build 0.3.81 clears the pointer when registering the signed images. All three launches ran in one iPhone process with debugger 0. The cancelled child returned 75 and Proton propagated 75. The subsequent run completed successfully.

Proton's ARM64EC helper started wine-call.exe through Wine's CreateProcessW path. Wine registered a distinct process and mapped the AMD64 image without a pool copy. FEXCore read the mapped entry at RVA 4096. WebKit executed the translated caller, the Wine child thread serviced RtlComputeCrc32 and the caller returned zero. The fixture still has its own Wasm memory and a restricted import bridge. This test uses a console launch, without a Steam game identity. It does not establish native Steam window thread support or game launch from the client.

The regular windows_start still uses code_pool. The private bootstrap currently requires a local signed build, an installed Windows pack and a Steam-installed ARM64 Proton. General Windows thread transitions, shared guest memory, callbacks, game launch through the real Steam session and matched FEX/Wasm performance measurements remain open.

Keep Steam and its controller layout decisions in the existing app. The signed game window participates in the same composition state machine as the native window. [Build notes](signed-steam.md) cover the separate 32-bit Wine and x86-64 console experiments. General Windows support still needs a compatible execution engine, OS calls, threads, graphics and Steam IPC.
