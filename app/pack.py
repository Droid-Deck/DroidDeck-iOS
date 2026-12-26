"""pack.py <out.ipa> <version>: puts the built program and its files into an app package."""
import base64
import os
import plistlib
import sys
import zipfile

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
    if os.environ.get("WIN64_SAMPLE"):
        with open(os.environ["WIN64_SAMPLE"], "rb") as f:
            page = page.replace(b"/*sample*/", base64.b64encode(f.read()))
    add("console.html", page.replace(b"/*sample*/", b""), 0o644)
    stage = os.environ.get("LOCAL_SIGNED_STEAM")
    web = os.environ.get("LOCAL_BOXEDWINE")
    if web:
        if not stage or os.environ.get("CI"):
            raise RuntimeError("Boxedwine is only enabled in local signed builds")
        for name in ("boxedwine.html", "boxedwine.css", "boxedwine-shell.js", "boxedwine.js", "boxedwine.wasm", "fsfs.js"):
            with open(os.path.join(web, "st-jit", name), "rb") as f:
                add("WebGame/" + name, f.read(), 0o644)
        with open(os.path.join(web, "data", "TinyCore15Wine11.0-web.zip"), "rb") as f:
            add("WebGame/wine.zip", f.read(), 0o644)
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
