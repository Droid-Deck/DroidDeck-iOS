# FEX decoder and Wasm experiments

The [Windows console](../../docs/signed-steam.md#on-device-fex-decoder) uses the single-instruction decoder built by `decoder.py` directly from upstream FEX. It reads PE32+ machine code on the phone. The IR files below belong to a separate test and are excluded from the app.

## Pre-optimization IR to WebAssembly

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

Only use these trusted fixtures. The decoder runs on the Thor. The text dump is an internal FEX format and still exposes FEX-specific operations and context offsets. Version 1 separates parsing from emission but retains those dependencies. The emitter assumes a two-block loop, 32-bit guest addresses in one Wasm page, a single thread, forward direction, fixed initial flag context and no faults. Intermediate flag results overwritten by later operations are discarded. Unknown inputs could hang or miscompile. These tests measure correctness for two functions only.

The on-device console uses decoded operands directly. Using the upstream IR builder would still require a structured export from FEX's frontend. Guest address translation, Wine transitions, exceptions, threading and code invalidation remain open.
