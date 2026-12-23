"""pack.py <out.ipa> <version>: puts the built program and its files into an app package."""
import hashlib
import json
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
with open(os.path.join(app, "windows-pack.json")) as f:
    pack = json.load(f)
with open(os.path.join(app, "..", "wine", "out", os.path.basename(pack["url"])), "rb") as f:
    windows = f.read()
if hashlib.sha256(windows).hexdigest() != pack["sha256"]:
    sys.exit("wine/out has another " + os.path.basename(pack["url"]) + " than app/windows-pack.json says")
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    def add(name, data, mode):
        entry = zipfile.ZipInfo("Payload/DroidDeck.app/" + name, (2026, 1, 1, 0, 0, 0))
        entry.create_system, entry.external_attr, entry.compress_type = 3, (0o100000 | mode) << 16, zipfile.ZIP_DEFLATED
        z.writestr(entry, data)
    add("Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY), 0o644)
    add("windows.zip", windows, 0o644)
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
