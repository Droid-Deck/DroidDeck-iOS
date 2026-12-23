"""pack.py [--folder] [Madeira's app/Madeira folder]: puts our part of Wine (ours.txt) into the zip that build.sh puts into the app. app/windows-pack.json says which.
--folder: into the folder out/pack instead, for dev.sh."""
import hashlib, json, os, shutil, sys, zipfile

here = os.path.dirname(os.path.abspath(__file__))
folder = "--folder" in sys.argv
if folder:
    sys.argv.remove("--folder")
with open(os.path.join(here, "ours.txt")) as f:
    wanted = {n for line in f if line[0] != "#" for n in line.split()}
ours, madeira = os.path.join(here, "out"), sys.argv[1] if len(sys.argv) > 1 else "D:/dd-ios-wine/Madeira/app/Madeira"
files = {"without.txt": os.path.join(here, "without.txt")}
for root, names in ((madeira, ("arm64ec-windows", "aarch64-windows", "prefix-template.tar.gz")),
                    (ours, ("arm64ec-windows", "aarch64-windows", "i386-windows", "libwindows.dylib", "windows.state"))):
    for name in names:
        top = os.path.join(root, name)
        found = [top] if os.path.isfile(top) else [os.path.join(d, f) for d, _, fs in os.walk(top) for f in fs]
        for f in found:
            if name.endswith("-windows") and os.path.basename(f) not in wanted:
                continue
            files[os.path.relpath(f, root).replace(os.sep, "/")] = f
if folder:
    to = os.path.join(ours, "pack")
    shutil.rmtree(to, ignore_errors=True)
    for name, f in files.items():
        os.makedirs(os.path.dirname(os.path.join(to, name)), exist_ok=True)
        shutil.copyfile(f, os.path.join(to, name))
    with open(os.path.join(to, "version"), "w") as f:
        f.write("dev")
    sys.exit()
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
