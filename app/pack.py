"""pack.py <out.ipa> <version>: puts the built program and its files into an app package."""
import base64
import hashlib
import json
import os
import plistlib
import sys
import zipfile
from pathlib import Path

app, build = os.path.dirname(os.path.abspath(__file__)), os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build")
out, version = sys.argv[1:]
with open(os.path.join(app, "Info.plist"), "rb") as f:
    info = plistlib.load(f)
info["CFBundleShortVersionString"] = version
info["CFBundleVersion"] = os.environ.get("BUILD_NUMBER", "1")
files = [os.path.join(build, n) for n in ("DroidDeck", "app.dylib", "libMacShim.dylib")]
files += [os.path.join(app, n) for n in sorted(os.listdir(app)) if n.endswith(".png") or n in ("angle.metal", "unlock.js", "windows-pack.json")]
files += [os.path.join(app, "..", n) for n in ("LICENSE", "NOTICE.md")]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    def add(name, data, mode):
        entry = zipfile.ZipInfo("Payload/DroidDeck.app/" + name, (2026, 1, 1, 0, 0, 0))
        entry.create_system, entry.external_attr, entry.compress_type = 3, (0o100000 | mode) << 16, zipfile.ZIP_DEFLATED
        z.writestr(entry, data)
    add("Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY), 0o644)
    with open(os.path.join(app, "console.html"), "rb") as f:
        page = f.read()
    with open(os.path.join(app, "win64.js"), "rb") as f:
        page = page.replace(b"/*runtime*/", f.read())
    decoder = os.environ.get("FEX_DECODER")
    if decoder:
        with open(decoder, "rb") as f:
            module = f.read()
        if not module.startswith(bytes.fromhex("0061736d01000000")):
            raise ValueError("Expected a FEX Wasm decoder")
        with open(decoder + ".LICENSE", "rb") as f:
            add("FEX-LICENSE.txt", f.read(), 0o644)
        with open(os.path.join(app, "fex.js"), "rb") as f:
            page = page.replace(b"/*frontend*/", f.read()).replace(b"/*decoder*/", base64.b64encode(module))
    else:
        page = page.replace(b"/*decoder*/", b"")
    if os.environ.get("WIN64_SAMPLE"):
        with open(os.environ["WIN64_SAMPLE"], "rb") as f:
            page = page.replace(b"/*sample*/", base64.b64encode(f.read()))
    add("console.html", page.replace(b"/*sample*/", b""), 0o644)
    bootstrap = os.environ.get("LOCAL_WINE_BOOT")
    if bootstrap and not os.environ.get("LOCAL_SIGNED_PE"):
        raise RuntimeError("Wine bootstrap requires signed PE images")
    if os.environ.get("LOCAL_SIGNED_PE") and not os.environ.get("LOCAL_WINDOWS_PACK"):
        raise RuntimeError("Signed images need the matching Windows pack")
    if os.environ.get("LOCAL_WINDOWS_PACK"):
        if os.environ.get("CI") or not os.environ.get("LOCAL_FEX_LIFT"):
            raise RuntimeError("Signed Wine probe requires a local FEX build")
        manifest = json.loads((Path(app) / "windows-pack.json").read_bytes())
        with open(os.environ["LOCAL_WINDOWS_PACK"], "rb") as pack:
            if hashlib.sha256(pack.read()).hexdigest() != manifest["sha256"]:
                raise ValueError("Windows pack does not match windows-pack.json")
            with zipfile.ZipFile(pack) as windows:
                if bootstrap:
                    library = (Path(bootstrap) / "libwindows.dylib").read_bytes()
                    state = (Path(bootstrap) / "windows.state").read_bytes()
                    modules = (Path(app).parent / "wine/SignedModules.h").read_text().splitlines()
                    names = ["ntdll.dll"] + [line.split('"')[1] for line in modules] + ["steam.exe"]
                    sources = {name: (Path(bootstrap) / name).read_bytes() for name in names}
                    pair = [hashlib.sha256(data).hexdigest() + "  " + name
                            for name, data in [("libwindows.dylib", library), ("windows.state", state), *sources.items()]]
                    if pair != (Path(bootstrap) / "signed-wine.sha256").read_text().splitlines():
                        raise ValueError("Wine library and session state map must come from the same build")
                    add("Frameworks/libwindows.dylib", library, 0o755)
                    add("windows.state", state, 0o644)
                    add("steam-helper.bin", sources["steam.exe"], 0o644)
                else:
                    sources = {"ntdll.dll": windows.read("arm64ec-windows/ntdll.dll")}
                    add("Frameworks/libwindows.dylib", windows.read("libwindows.dylib"), 0o755)
        if os.environ.get("LOCAL_SIGNED_PE"):
            folder = Path(os.environ["LOCAL_SIGNED_PE"])
            raw = (folder / "signed-pe.json").read_bytes()
            index = json.loads(raw)
            expected = {"ntdll.dll", "steam.exe", "lsteamclient.dll"}
            if bootstrap:
                expected.update(sources)
            if index["pack"] != manifest["sha256"] or set(index["modules"]) != expected:
                raise ValueError("Mismatched signed Windows images")
            for name, data in sources.items():
                if index["modules"][name]["source"] != hashlib.sha256(data).hexdigest():
                    raise ValueError("Signed image must match the Wine runtime " + name)
            for name, module in index["modules"].items():
                library = "PE-" + Path(name).stem + ".dylib"
                data = (folder / library).read_bytes()
                if module["library"] != library or hashlib.sha256(data).hexdigest() != module["sha256"]:
                    raise ValueError("Changed signed image " + name)
                add("Frameworks/" + library, data, 0o755)
            add("signed-pe.json", raw, 0o644)
    if os.environ.get("LOCAL_FEX_LIFT"):
        if os.environ.get("CI"):
            raise RuntimeError("FEX lift is only enabled in local builds")
        root = Path(app).parent / "tools/fex-wasm"
        wabt = root / "node_modules/wabt"
        lift = Path(os.environ["LOCAL_FEX_LIFT"])
        add("Frameworks/FEXLift.dylib", lift.read_bytes(), 0o755)
        notice = lift.with_name("Proton-helper-LICENSE.txt")
        if notice.exists():
            add(notice.name, notice.read_bytes(), 0o644)
        add("WABT-LICENSE.txt", (wabt / "LICENSE").read_bytes(), 0o644)
        verify = (root / "verify.mjs").read_text().splitlines()
        if verify.pop(0) != "import {decode,lower} from './adapter.mjs';":
            raise ValueError("Unexpected FEX adapter import")
        expected = [json.loads((root / name).read_bytes()) for name in ("kernel.json", "variant.json")]
        test = (root / "lift.html").read_bytes().replace(b"/*expected*/", json.dumps(expected).encode())
        if os.environ.get("LOCAL_SIGNED_PE"):
            guest = lift.with_name("wine-heap.exe" if bootstrap else "wine-call.exe").read_bytes()
            pin = ("f6c7b9f0466ca29f559d2d389ea9259a5fe15e3ee9faffe7a2e4eb1aa55586c8" if bootstrap else
                   "ba6bf2c75f4253bab27bea52c6767932d42702aa371ed311557017e3b1597493")
            if not notice.exists() or hashlib.sha256(guest).hexdigest() != pin:
                raise ValueError("Expected the pinned Win64 call fixture and Proton build")
            test = test.replace(b"/*guest*/", b"" if bootstrap else base64.b64encode(guest))
            if bootstrap:
                add("wine-call.bin", guest, 0o644)
            test = test.replace(b"/*loader*/", (Path(app) / "win64.js").read_bytes())
        test = test.replace(b"/*adapter*/", (root / "adapter.mjs").read_bytes())
        test = test.replace(b"/*verify*/", "\n".join(verify).encode())
        add("lift.html", test.replace(b"/*wabt*/", base64.b64encode((wabt / "index.js").read_bytes())), 0o644)
    stage = os.environ.get("LOCAL_SIGNED_STEAM")
    web = os.environ.get("LOCAL_BOXEDWINE")
    if web:
        if not stage or os.environ.get("CI"):
            raise RuntimeError("Boxedwine is only enabled in local signed builds")
        from web_runtime import runtime
        for name, data in runtime(web, os.environ.get("BOXEDWINE_TARGET", "st-jit")).items():
            add("WebGame/" + name, data, 0o644)
        with open(os.path.join(app, "webgame.js"), "rb") as f:
            add("WebGame/webgame.js", f.read(), 0o644)
        with open(os.path.join(build, "webgame-start.exe"), "rb") as f:
            add("WebGame/launcher.bin", f.read(), 0o644)
        with open(os.path.join(build, "lsteamclient.dll"), "rb") as f:
            add("WebGame/bridge.bin", f.read(), 0o644)
    if stage:
        if os.environ.get("CI"):
            raise RuntimeError("Steam libraries are for personal device builds only")
        with open(os.path.join(stage, "steam-build.txt"), "rb") as f:
            stamp = f.read()
        if not stamp.isdigit():
            raise ValueError("Missing Steam build number")
        libs = sorted(n for n in os.listdir(stage) if n.endswith(".dylib"))
        expected = set("""chromehtml crashhandler filesystem_stdio friendsui gameclient helper ipcserver
                        libaudio libcef libEGL libGLESv2 libgtier0 libgvstdlib libhtier0 libhvstdlib
                        libtier0_s libvideo libvstdlib_s steamclient steamservice steamui vgui2_s""".split())
        if set(libs) != {name + ".dylib" for name in expected}:
            raise ValueError("Incomplete Steam staging directory")
        add("steam-build.txt", stamp, 0o644)
        with open(os.path.join(stage, "steam-packages.json"), "rb") as f:
            manifest = f.read()
        if json.loads(manifest)["version"] != stamp.decode():
            raise ValueError("Steam packages do not match the signed libraries")
        add("steam-packages.json", manifest, 0o644)
        for name in libs:
            with open(os.path.join(stage, name), "rb") as f:
                add("Frameworks/" + name, f.read(), 0o755)
    with open(os.path.join(app, "..", "unlock", "Info.plist"), "rb") as f:
        helper = plistlib.load(f)
    helper.update({k: info[k] for k in ("CFBundleShortVersionString", "CFBundleVersion")})
    add("PlugIns/Unlock.appex/Info.plist", plistlib.dumps(helper, fmt=plistlib.FMT_BINARY), 0o644)
    with open(os.path.join(build, "UnlockHelper"), "rb") as f:
        add("PlugIns/Unlock.appex/Unlock", f.read(), 0o755)
    for path in files:
        with open(path, "rb") as f:
            add(os.path.basename(path), f.read(), 0o755 if path.endswith("DroidDeck") else 0o644)
print("%s: %.1f MB" % (out, os.path.getsize(out) / 1e6))
