"""Regenerate the small pre-RA fixtures on a rooted Thor with DroidDeck's Linux FEX."""
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile


def run(*args):
    return subprocess.check_output(args, timeout=60)


def adb(*args):
    return run("adb", *args)


def capture(work, variant):
    compiler = ["wsl"] if os.name == "nt" else []
    run(*compiler, "gcc", "-static", "-nostdlib", *(["-DVARIANT"] if variant else []),
        "kernel.S", "-o", work + "/guest")
    native = run(*compiler, "./" + work + "/guest")
    if len(native) != 400:
        raise ValueError("unexpected native output")
    lab = "/data/local/tmp/dd-ir-" + secrets.token_hex(16)
    script = f"""#!/system/bin/sh
set -eu
cd /data/data/com.droiddeck.launcher/files/linuxfs
mount -o rprivate none /
for d in proc dev sys; do mount -o bind /$d $d; done
mount -o bind {lab} tmp
export HOME=/tmp PATH=/usr/local/bin:/usr/bin:/bin TMPDIR=/tmp
if [ "$1" = dump ]; then export FEX_DUMPIR=stdout FEX_PASSMANAGERDUMPIR=beforeopt; fi
exec /system/bin/chroot . /usr/local/bin/FEX /tmp/guest
"""
    Path(work, "dump.sh").write_bytes(script.encode())
    adb("shell", "mkdir -m 700 " + lab)
    try:
        adb("push", work + "/guest", work + "/dump.sh", lab + "/")
        def fex(mode):
            return adb("exec-out", f"su -c 'unshare -m sh {lab}/dump.sh {mode}'")
        if fex("run") != native:
            raise ValueError("FEX and native x86-64 disagree")
        marker = b"IR-pre 0x401040:"
        block, end, _ = fex("dump").split(marker, 1)[1].partition(b"@@@@@")
        if not end:
            raise ValueError("incomplete FEX dump")
        text = marker + b"\n".join(line.rstrip() for line in block.splitlines()).rstrip() + b"\n@@@@@\n"
        return {"ir":text.decode("ascii"), "expected":list(native)}
    finally:
        adb("shell", f"su -c 'rm -rf {lab}'")


if __name__ == "__main__":
    os.chdir(Path(__file__).resolve().parent)
    if adb("shell", "getprop ro.serialno").strip() != b"d234a848":
        raise SystemExit("Select the development Thor with ANDROID_SERIAL")
    if adb("shell", "pidof FEX || true").strip():
        raise SystemExit("An FEX session is active")
    with tempfile.TemporaryDirectory(dir=".") as directory:
        fixtures = [capture(Path(directory).name, variant) for variant in (False, True)]
    for name, fixture in zip(("kernel", "variant"), fixtures):
        Path(name + ".ir").write_bytes(fixture["ir"].encode("ascii"))
        Path(name + ".json").write_text(json.dumps(fixture["expected"])+"\n", encoding="utf8")
