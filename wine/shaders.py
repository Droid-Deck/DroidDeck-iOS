"""Shaders that DXMT embeds in compiled form. Only Apple's Metal compiler makes them, so they come from builds of the same sources:
DXMT's own v0.80 release (its three air_*.metal files are identical to Madeira's) and the d3d11.dll in Madeira's repository. Runs in the container."""
import hashlib
import io
import pathlib
import struct
import tarfile
import urllib.request

ROOT = pathlib.Path("/work/Madeira")
OUT = ROOT / "build/dxmt-ios/shader-headers"
RELEASE = "https://github.com/3Shain/dxmt/releases/download/v0.80/dxmt-v0.80-builtin.tar.gz"
SHA256 = "8f260e36b5739e68f3bad613381441385c4dc7b85b78ba8de653d5a6a264529d"
SOURCES = {  # git's names for the sources the release was built from
    "air_msad": "a623b9540df28d509bc056e8791a825a1564b8c0",
    "air_samplepos": "5bae95d34362c5d5289a49110ac8d7c96cbdf490",
    "air_tessellation": "56ba86e93e4aa38777164a875d78c691111f89ab",
}
INSIDE = {"air_msad": b"dxmt.msad", "air_samplepos": b"dxmt.sample_pos", "air_tessellation": b"dxmt.generate"}


def blocks(data, magic, size):
    at = data.find(magic)
    while at >= 0:
        n = size(data, at)
        if 64 < n < 4 << 20 and at + n <= len(data):
            yield data[at:at + n]
        at = data.find(magic, at + 1)


def write(name, data):
    (OUT / (name + ".h")).write_text("unsigned char %s[] = {%s};\nunsigned int %s_len = %d;\n" % (name, ",".join(map(str, data)), name, len(data)))
    (OUT / (name + ".metallib")).write_bytes(data)
    print("  %s: %d bytes" % (name, len(data)))


def only(name, found):
    found = list(set(found))
    if len(found) != 1:
        raise SystemExit("%s: expected one, found %d" % (name, len(found)))
    write(name, found[0])


OUT.mkdir(parents=True, exist_ok=True)
for name, want in SOURCES.items():
    text = (ROOT / "dxmt/src/airconv/shaders" / (name + ".metal")).read_bytes()
    if hashlib.sha1(b"blob %d\0" % len(text) + text).hexdigest() != want:
        raise SystemExit(name + ".metal has changed: find the DXMT release that was built from it")
saved = pathlib.Path("/work/dxmt-v0.80.tar.gz")
if not saved.exists():
    saved.write_bytes(urllib.request.urlopen(RELEASE).read())
data = saved.read_bytes()
if hashlib.sha256(data).hexdigest() != SHA256:
    saved.unlink()
    raise SystemExit("DXMT's release does not have the expected checksum")
unix = tarfile.open(fileobj=io.BytesIO(data)).extractfile("v0.80/x86_64-unix/winemetal.so").read()
air = list(blocks(unix, bytes.fromhex("dec0170b"), lambda d, i: sum(struct.unpack_from("<2I", d, i + 8))))
for name, sign in INSIDE.items():
    only(name, [b for b in air if sign in b])
dll = (ROOT / "app/Madeira/arm64ec-windows/d3d11.dll").read_bytes()
libraries = list(blocks(dll, b"MTLB", lambda d, i: struct.unpack_from("<Q", d, i + 16)[0]))
only("dxmt_command", [b for b in libraries if b"cs_clear_texture" in b or b"vs_present_quad" in b])
