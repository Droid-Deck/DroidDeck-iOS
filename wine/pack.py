"""pack.py [dev]: puts our part of Wine (ours.txt) into a zip. make.sh starts it, in the container.
By itself it makes the one that the app downloads: it goes into the release that app/windows-pack.json then names. dev: dev.zip, for dev.sh."""
import hashlib, json, os, sys, zipfile

dev = sys.argv[1:] == ["dev"]
with open("/ours/ours.txt") as f:
    wanted = {n for line in f if line[0] != "#" for n in line.split()}
files = {"without.txt": "/ours/without.txt"}
for root, names in (("/madeira", ("arm64ec-windows", "aarch64-windows")),
                    ("/ours/out", ("arm64ec-windows", "aarch64-windows", "i386-windows", "compat", "libwindows.dylib", "libvulkan_kosmickrisp.dylib", "windows.state", "cacert.pem"))):
    for name in names:
        top = os.path.join(root, name)
        found = [top] if os.path.isfile(top) else [os.path.join(d, f) for d, _, fs in os.walk(top) for f in fs]
        for f in found:
            # the programs and driver libraries that inside.sh builds as ARM64EC go in by where they are: their names would take Madeira's 32-bit ones along
            if name.endswith("-windows") and os.path.basename(f) not in wanted and not (f.startswith("/ours/out/arm64ec-windows/") and f.endswith((".exe", ".sys"))):
                continue
            files[os.path.relpath(f, root)] = f
to = "/to/dev.zip" if dev else "/to/windows.zip"
with zipfile.ZipFile(to, "w") as z:
    for name in sorted(files):
        with open(files[name], "rb") as f:  # a fixed date: the same files make the same zip
            z.writestr(zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0)), f.read(), zipfile.ZIP_DEFLATED, 1 if dev else 9)
    if dev:
        z.writestr("version", "dev")
if not dev:
    with open(to, "rb") as f:
        sha = hashlib.sha256(f.read()).hexdigest()
    pack = {"url": "https://github.com/Droid-Deck/DroidDeck-iOS/releases/download/windows-%s/windows-%s.zip" % (sha[:12], sha[:12]), "sha256": sha, "size": os.path.getsize(to)}
    os.replace(to, "/to/" + os.path.basename(pack["url"]))
    with open("/app/windows-pack.json", "w", newline="\n") as f:
        f.write(json.dumps(pack, indent=1) + "\n")
    print(pack["url"])
print(len(files), "files,", sum(os.path.getsize(f) for f in files.values()) // 10**6, "MB unpacked")
