# FEX decoder and Wasm experiments

The [Windows console](../../docs/signed-steam.md#on-device-fex-decoder) uses the single-instruction decoder built by `decoder.py` directly from upstream FEX. It reads PE32+ machine code on the phone. The IR files below belong to a separate test and are excluded from the app.

## Live FEXCore frontend

`lift.py` uses the same unmodified FEX submodule as Madeira (tested at 1dc6ed4932bd231df1c53dd7b8043ffdee0ac34a).
The adapter builds an x86-64 guest thread with FEX's decoder, opcode dispatcher and empty pass manager.
It calls GenerateIR directly, checks the consumed bytes and instruction count and rejects a populated CPU backend.
FEX's native JIT is linked as part of FEXCore. The adapter never initializes it. An ARM instruction cache flush aborts the diagnostic.

From this directory on x86-64 Linux, use GCC, binutils, Clang 18, CMake, Ninja, Node and the FEX build prerequisites. Use separate output directories for host and device.

```sh
npm ci --ignore-scripts
python3 lift.py "$MADEIRA/FEX" ~/fex-host
python3 lift.py "$MADEIRA/FEX" ~/fex-phone --ios-sdk "$SDK" --libcxx "$LIBCXX"
```

The host test translates both loops twice in one process and compares the dumps before running the same Wasm checks as the captured tests.
The Linux cross build uses llvm-ar-14, llvm-ranlib-14, ld64.lld-18, libc++ 20 headers (the directory ending in `include/c++/v1`) and an iPhoneOS SDK with libc++ memory resource symbols. The SDK directory name must match `iPhoneOS*.sdk`. Package locally with `LOCAL_FEX_LIFT` pointing to the resulting FEXLift.dylib. For the optional signed Wine load test set `LOCAL_WINDOWS_PACK` to the archive pinned by app/windows-pack.json. The packer checks its SHA-256 and includes only the native library. Keep these test builds private.

Open Windows console → FEX IR. The signed library contains read-only x86 bytes assembled from kernel.S. The phone generates the IR, serializes it and assembles the Wasm locally in WKWebView. The diagnostic needs no network, Thor trace, prebuilt guest Wasm or debugger. The expected x86 results are only used for comparison.

### Valve Proton fixture

Pass `--proton /path/to/Proton` to both builds to include the unchanged `strchrW` function from Valve's `steam_helper/steam.c` at e78e12322b45bb31e95420a98d41e9aa13c2c07f. Keep the generated Proton-helper-LICENSE.txt beside FEXLift.dylib when packaging. Clang 18 compiles the function in isolation for x86_64-w64-mingw32. Source and machine code hashes pin the trusted input. This exercises Windows register arguments, a UTF-16 memory load, five basic blocks with forward and backward branches, and a pointer result in RAX. The test checks 54 calls against UTF-16 code unit searches including embedded NUL, surrogate pairs and a long input. It also checks the return address and RSP.

This is a compiler test for one function. Proton's complete steam.exe in the Windows pack targets ARM64EC and still needs Wine's loader. The adapter only models the flags read by the fixtures. It uses a private Wasm page and has no shared guest address space with Wine.

### Signed ARM64EC images

On the Windows development host, use pefile 2024.8.26 and LLVM with clang and ld64.lld. From the repository root, with the personal Windows pack matching app/windows-pack.json, run

```powershell
python tools/signed_pe.py build/wine-pinned.zip build/pe
python tools/test_signed_pe.py build/wine-pinned.zip build/pe
$env:LOCAL_WINDOWS_PACK = "build/wine-pinned.zip"
$env:LOCAL_SIGNED_PE = "build/pe"
```

Use those options alongside LOCAL_FEX_LIFT built with `--proton`. Keep the generated wine-call.exe and Proton-helper-LICENSE.txt beside the dylib. The normal local installer signs the three additional dylibs. The packer excludes this route from CI. Keep the generated files in the ignored build directory.

The linker preserves the pinned ARM64EC PE header, executable bytes and relative section locations. It translates internal data DIR64 entries to ordinary dyld rebases. The diagnostic verifies each pointer after loading, checks Wine's RtlCompareMemory and RtlComputeCrc32 and fills ten ntdll auxiliary import slots in Proton's two images. The lsteamclient RtlImageNtHeader stub is validated against the expected ARM64 instruction sequence and slot before packaging. No executable code is written at runtime.

This tests only the pinned build and one instance of each module. The remaining data sections share a writable, non-executable segment. The probe skips normal Wine process startup, TLS, exceptions, other import libraries and per-process data isolation. It never calls the Proton entry points. Real startup still needs those facilities from Wine and Madeira.

### Optional Wine process bootstrap

This variant builds ntdll and the DLLs in wine/SignedModules.h from the same Madeira Wine tree. It rebuilds Proton's steam.exe from the pinned steam_helper/steam.c with the same iOS TEB access as those DLLs. The shell supplies signed image bases and restores their writable sections on teardown. Wine registers the DLLs with alloc_module, initializes ARM64EC dispatch slots with update_load_config, processes imports with fixup_imports and redirects native auxiliary slots with arm64ec_redirect_ptr. The public x64 slots retain Madeira's normal handling. Wine allocates thread TLS and calls process_attach before entering the test. Use `python tools/check_signed_wine.py <shell-log> --steam-dlls --wine-log <madeira-log>` to require all signed DLL entry returns.

Use a local completed Wine build from wine/make.sh for the matching Windows pack. From the repository root in PowerShell, build a second private library in an ephemeral container. The normal build volume is mounted read-only.

```powershell
New-Item -ItemType Directory -Force build/signed-wine | Out-Null
docker run --rm -v ios-wine-work:/work:ro -v "${PWD}/wine:/from:ro" -v "${PWD}/build/signed-wine:/to" droiddeck-ios-wine bash /from/signed/pe.sh
docker run --rm -v ios-wine-work:/work:ro -v "${PWD}/wine:/from:ro" -v "${PWD}/build/signed-wine:/to" droiddeck-ios-wine bash /from/signed/build.sh
$env:LOCAL_WINE_BOOT = "build/signed-wine"
$env:LOCAL_SIGNED_PE = "build/pe-boot"
python tools/signed_pe.py build/wine-pinned.zip build/pe-boot --bootstrap build/signed-wine
python tools/test_signed_pe.py build/wine-pinned.zip build/pe-boot build/signed-wine
```

Set this alongside LOCAL_SIGNED_PE and its prerequisites. Rebuild FEXLift with the mapped entry export. The iPhone needs the existing Windows pack under Documents/windows and Steam's installed ARM64 Proton. A fresh copy of Proton's default prefix goes under the app's temporary directory. Wine starts the signed ARM64EC helper ddsteam.exe with wine-call.exe as its argument. The standalone fixture sets MADEIRA_NO_STEAM_IDENTITY to avoid publishing Madeira's fallback Thumper identity.

The private ARM64EC build uses Madeira's thread-local TEB slot because iOS reserves x18. The initial image in Wine's PEB points to the same helper loaded by dyld, which has already applied its relocations. Proton uses CreateProcessW. The child follows Madeira's Wine startup through PE mapping, thread creation and server registration. In place of the native JIT copy of child ntdll, a request loop on that child thread services the CRC import. FEX lifts the entry directly from Wine's mapping after checking the pinned code section. WebKit still has a separate Wasm memory populated from the same fixture. No general child loader, shared guest memory or arbitrary import dispatch is provided yet.

Dismiss the console during startup to exercise cancellation, then reopen and run again. Check the private logs with `python tools/check_signed_wine.py <shell-log> --child --cancel-relaunch --wine-log <last-madeira-log>`. This checks the shell lifecycle and the last run's child creation, mapping, entry address, DLL returns and status propagation. The regular Wine build does not apply these patches.

For a separate console run with Proton's Steam setup, include the signed Steam libraries and launch DroidDeck with `--signed-steam-windows`. The probe uses app ID 0 and a disposable prefix. It passes the signed gameclient handle to Wine. Proton loads lsteamclient, sets up the registry and starts its hidden window thread. The standalone run leaves Steam identity unset. Use `--steam-windows` in place of `--child` for the extra log checks. Neither console run launches from the Steam library UI.

Wine's EC bitmap uses 4 KiB pages even on this 16 KiB host. The packer rejects native and x86 ranges sharing an EC page. The private loader marks only native ranges from each signed image's CodeMap. Madeira's ios_jit_mark_ec_range writes bitmap entries without allocating a code pool.

For live Steam, choose Start Steam without JIT, wait for Home, hold the controller icon and select Windows console. Press FEX IR. With no game active the probe uses the launcher's gameclient, opens a SteamClient017 pipe, connects to the global user and releases both before starting Proton. Add `--steam-log <probe.log>` to `--steam-windows` to check each connection, signed launch and the final session's Wine errors. Keep these logs private.

### Translated Win64 call into Wine

`--proton` compiles wine-call.c with clang-18, lld-link-18 and the MinGW-w64 ntdll import library. Rebuild both signed PE images and FEXLift when updating the fixture. The test pins the PE32+ file because the code offsets, writable section and continuations are specific to that build. Without a Wine process the console maps the embedded PE. With the private bootstrap, FEX reads the mapped entry and WebKit receives a 20 KiB snapshot of the same child image. The bootstrap HTML contains no second executable. The mapper checks the FEX entry, uses the actual base and binds two imports to numeric IDs.

The emitter traps addresses that would wrap when narrowed to Wasm32. It saves nonvolatile Win64 general registers across calls, including RSI which holds the buffer address. Each FEX ExitFunction Call suspends the caller. WebKit checks the stack and return address, dispatches the import using RCX, RDX and R8, then resumes the continuation with RAX and the updated buffer.

The Wine child reads the mapped PE section table and allocates a separate 64 KiB guest stack with NtAllocateVirtualMemory. WebKit maps its address into the last page of Wasm memory. The emitter checks the whole access before narrowing an address. It permits writes to the stack and writable data sections. WebKit and the native handler independently bound import buffers to one data section or the stack, up to 4 KiB per call.

RtlFillMemory writes directly into the mapped destination. RtlComputeCrc32 reads from Wine after the guest sends the requested range. Both replies carry the resulting bytes back to WebKit. The caller checks both checksums and reloads the changed bytes. Only imported buffers are synchronized. The stack frame, import bindings and other guest stores stay in Wasm. The Node test substitutes a mock service and rejects independently corrupted memory and CRC replies for each region.

Rebuild the private Wine library for the signed_windows_child_v4 interface and rebuild FEXLift for fex_lift_section and fex_lift_x86. Wine validates the mapped transfer address against the PE entry and passes the readable, non-writable executable section to FEX. The live translator uses the actual address and limits decoding to that section with a 256-instruction budget. The host harness feeds section bytes through stdin. The live heap test uses 16 bytes of padding before the entry so the verifier needs `--entry-rva 0x1010`. Earlier builds default to 0x1000. Only the phone calls Wine.

### i386 Steam library diagnostic

Rebuild signed_pe.py metadata with the bootstrap modules and rebuild the app. For a trusted local installation, launch the development build with `--signed-steam-windows --fex-pe32 "Peggle Deluxe/Peggle.exe"`. Choose Steam without JIT, then Windows console and FEX IR in the controller menu. The path is relative to the local Steam common directory. Omitting the PE32 option retains the AMD64 test. The game bytes stay in the installed Steam library and are excluded from the IPA.

Madeira's ENABLE_GUEST_WINDOW keeps the x86 guest program counter separate from the iOS address. The test uses one guest thread with a mirrored image, stack and TEB32. It stops after 256 blocks or on unsupported IR or imports. Use `python tools/check_pe32_start.py <shell-log> <madeira-log> <probe-log>` to check the current Peggle stop, Wine child identity, guest window release and Steam connection. The optional host test `node tools/fex-wasm/test.mjs --lift <build> --proton --pe32 <absolute-exe-path>` uses mock imports and a synthetic TEB. Neither test proves gameplay.

### Calls within the guest image

The live heap build calls a separate x86-64 checksum function. For a call into the entry section, WebKit requests the target RVA from the signed FEX frontend on the phone. Each translated function has a Wasm instance in a session-local cache. Instances share memory. The dispatcher saves the caller's nonvolatile integer registers, checks the return address and stack pointer, and passes RCX, RDX, R8 and R9 to the callee. It limits the run to 256 calls including imports. Tail calls, cross-module translation, vector arguments and unwinding remain open.

Use `--steam-windows --entry-rva 0x1010 --guest-calls --wine-log <last-wine-log> --steam-log <probe-log>` with tools/check_signed_wine.py. Add `--cancel-live-heap` for a run launched with `--cancel-live-heap-once` followed by a successful run in the same process. The verifier expects one callee translation in each of these sessions and three guest calls on success.

### Wine heap allocations

With LOCAL_SIGNED_PE and the Wine bootstrap enabled, keep the generated wine-heap.exe beside FEXLift and rebuild the signed ntdll export metadata. The packer stages this second build of wine-call.c under the original launch name. The standalone test still uses wine-call.exe.

The live caller passes six arguments to RtlCreateHeap via RCX, RDX, R8, R9 and two stack slots. The child thread owns one private Wine heap. RtlAllocateHeap returns full 64-bit pointers. Wasm mirrors up to 128 zeroed allocations within 16 MiB. The address check covers the full access and removes freed ranges. Only the requested import buffers synchronize with Wine. General heap flags, shared memory and concurrent guest threads remain unsupported.

Use `--heap` in place of `--stack` to check the image and stack calls, both allocation addresses, the fill at offset 24, the CRC at offset 4088, both frees and heap destruction on successful runs. The Node test also checks the generated Wasm traps on a range overrun, a mismatched high word and a freed pointer.

## Captured pre-optimization IR to WebAssembly

This standalone experiment tests the boundary before FEX allocates host registers. It leaves DroidDeck's Steam, Peggle and native FEX paths unchanged.

## Reproduce

From this directory with Node and npm installed, run

```sh
npm ci --ignore-scripts
npm test
node test.mjs --web
```

The last command writes a self-contained browser test under `web/`. Serve it over localhost with JavaScript MIME types or bundle the files in the development MacProbe web directory. The page parses the captured IR, serializes and reads the version 1 operation records, emits Wasm text, assembles with WABT and executes the modules in WebKit. Only test data and the compiler are packaged. The module receives seed and count, never reference output.

To refresh the fixtures on Windows, select the development Thor with ANDROID_SERIAL and run `python capture.py` from this directory. This needs adb, root on the Thor, DroidDeck's installed Linux FEX and x86-64 WSL with GCC. Leave other FEX sessions stopped. It runs both variants of kernel.S natively and under FEX, requires byte-identical output and captures the function at 0x401040 with FEX_PASSMANAGERDUMPIR=beforeopt. Temporary mounts are private to each run. Only the two IR sections and expected output arrays are retained.

## Results

On December 26, 2026 both Node and a localhost WKWebView in MacProbe on iPhone 15 Plus, iOS 27.3.1, returned the following results without attaching a debugger.

| Program | IR records | Wasm bytes | Inputs passed | Matched bytes | Distinct RFLAGS |
|---|---:|---:|---:|---:|---:|
| Shift, XOR, add | 145 | 1343 | 25 | 400 | 10 |
| Shift, OR, subtract | 144 | 1335 | 25 | 400 | 8 |

Each case compares EAX, ECX and the flags stored by PUSHFQ/POP after a compare. It also verifies a synthetic return address and restored stack pointer. The Node tests reject incorrect output, unknown opcodes, unsupported branch conditions and unknown record versions.

## Limits

### Wine loader diagnostic

Run `python tools/test_loader_phone.py 'Limbo/limbo.exe'` from the repo with the development phone connected, unlocked and already configured for signed Steam. This restarts DroidDeck, so finish any active game first. It checks the installed path, launches via DVT without a debugger, waits for a fresh process marker and verifies Steam, Wine and shell logs under `build/loader-<pid>/`. Only the development driver uses a computer. With the explicit `--fex-test` argument the app opens the console 18 seconds after controls start and invokes FEX automatically. A timeout can mean slow startup or a modal dialog. The reported stop is a diagnostic checkpoint, not a successful game launch.

In a private signed build, pass `--signed-steam-windows --fex-loader --fex-pe32 'folder/program.exe'`. Select Windows console and FEX IR after starting signed Steam. Wine maps the installed executable and i386 ntdll. FEX starts translating at the relocated LdrInitializeThunk from Wine's system DLL initialization block. The mapped ntdll, stack frame, PEB32 and TEB32 are snapshots. Writes stay in WebKit. This diagnostic runs before the executable entry point and does not use the five-call game import adapter. Omitting `--fex-loader` retains the separate executable entry diagnostic.

For a private host regression, append `--loader32 path/to/relocated-ntdll.img guest-base thunk-rva` to the live test command with a mapped i386 ntdll image from the matching Wine pack. This fixture uses a synthetic thread context and zeroed PEB. Keep binaries outside Git. Atomic fetch-add only applies to the private single-executor memory. Shared memory, guest thread scheduling and complete flags across blocks remain open.

### Loop fixtures

Only use these trusted fixtures. The captured tests use Thor dumps. The live frontend generates its own. The text dump is an internal FEX format and still exposes FEX-specific operations and context offsets. Version 1 separates parsing from emission but retains those dependencies. The emitter assumes a two-block loop, 32-bit guest addresses in one Wasm page, a single thread, forward direction, fixed initial flag context and no faults. Intermediate flag results overwritten by later operations are discarded. Unknown inputs could hang or miscompile. These tests measure correctness for two functions only.

The separate PE console still uses decoded operands directly. Generalizing the live frontend requires a stable structured export, guest address translation, Wine transitions, exceptions, threading and code invalidation.

## Bridge benchmark

Add `--bench` to the phone driver command. The private diagnostic runs four groups in order with 1, 16, 16 and 1 calls per message before starting the loader. Each group discards 20 warmups and measures 512 sequential WebKit messages to the signed Wine child thread. Every message resolves the real GetCurrentProcessId export once. Batches check that all 16 results match and return one scalar. The driver validates a consistent nonzero PID across groups.

The p50 and p95 use the interval between consecutive native completion timestamps. Each interval includes the previous reply, JavaScript checking and posting the next request, and native work. JavaScript elapsed time measures all 512 waits with performance.now(). This is a closed-loop latency measurement. It excludes ordinary per-call log writes and does not establish what fraction of game calls can be grouped. To compare against the HUD, record actual crossings and blocked time per presented frame once the game is rendering.

## Backend references

* [WKWebView JIT bench](https://github.com/gagarinyury/wkwebview-jit-bench) compares fused, chained and cross-module loops. Repeat with identical FEX IR and guest inputs, checking final registers, flags and memory before timing. Keep cold translation separate.
* [QEMU Wasm](https://github.com/ktock/qemu-wasm/blob/master/tcg/wasm32.c) uses per-thread translation state and Wasm table entries. A shared worker memory alone cannot make native Wine mappings visible in WebKit.
* [v86](https://github.com/copy/v86/blob/master/src/rust/jit.rs) tracks hot code and dirty pages. Before reusing code across mappings, track the pages each translated region covers and invalidate on write, unmap or remap.
* [Boxedwine64](https://github.com/andrewnakas/Boxedwine64) is a reference for guest address spaces, worker lifetimes and wineserver reuse. Keep the signed Proton stack and test handle isolation across sequential launches.
* [WasmWebViewRuntime](https://github.com/adammharris/WasmWebViewRuntime) separates bulk transfers from blocking host calls. Its worker and scheme handler transport differs from our script messages with replies.
