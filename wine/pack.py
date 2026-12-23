"""pack.py [Madeira's app/Madeira folder]: puts Wine and its files into one zip for the app to download. app/windows-pack.json says which."""
import hashlib, json, os, sys, zipfile

here = os.path.dirname(os.path.abspath(__file__))
ours, madeira = os.path.join(here, "out"), sys.argv[1] if len(sys.argv) > 1 else "D:/dd-ios-wine/Madeira/app/Madeira"
files = {}
for root, names in ((madeira, ("arm64ec-windows", "aarch64-windows", "nls", "prefix-template.tar.gz")),
                    (ours, ("arm64ec-windows", "libwindows.dylib", "windows.state"))):
    for name in names:
        top = os.path.join(root, name)
        found = [top] if os.path.isfile(top) else [os.path.join(d, f) for d, _, fs in os.walk(top) for f in fs]
        for f in found:
            files[os.path.relpath(f, root).replace(os.sep, "/")] = f
to = os.path.join(ours, "windows.zip")
with zipfile.ZipFile(to, "w") as z:
    for name in sorted(files):
        with open(files[name], "rb") as f:  # a fixed date: the same files make the same zip
            z.writestr(zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0)), f.read(), zipfile.ZIP_DEFLATED, 9)
with open(to, "rb") as f:
    sha = hashlib.sha256(f.read()).hexdigest()
pack = {"url": "https://github.com/Droid-Deck/DroidDeck-iOS/releases/download/windows-%s/windows-%s.zip" % (sha[:12], sha[:12]), "sha256": sha, "size": os.path.getsize(to)}
os.replace(to, os.path.join(ours, os.path.basename(pack["url"])))
with open(os.path.join(here, "..", "app", "windows-pack.json"), "w", newline="\n") as f:
    f.write(json.dumps(pack, indent=1) + "\n")
print(len(files), "files,", sum(os.path.getsize(f) for f in files.values()) // 10**6, "MB unpacked,", pack)
