"""macport.py <out-dir> <mach-o...>: turn native arm64 macOS dylibs into ones iOS will load.

Keeps the code untouched. Per file: take the arm64 slice, relabel LC_BUILD_VERSION as iOS, use iOS framework paths,
send libraries iOS lacks to libMacShim, and let imports that the named iOS library does not export be found in any
loaded image (flat lookup), which is where libMacShim answers. Writes shim_symbols.txt with what the shim must supply.
Approach from CyPort and macos-on-ios-public (both MIT).
"""
import pickle
import re
import struct
import sys
from pathlib import Path

import macgap

LC_REQ = 0x80000000
LOADS = {0x0C, 0x18 | LC_REQ, 0x1F | LC_REQ, 0x23 | LC_REQ}
LC_ID, LC_BUILD, LC_FIXUPS = 0x0D, 0x32, 0x34 | LC_REQ
FLAT = 0xFE
SHIM = "@rpath/libMacShim.dylib"
# dyld refuses a library that links the same file twice, so further missing libraries become these unused ones.
SPARE = ["/usr/lib/lib%s.dylib" % n for n in (
    "bz2.1.0", "sqlite3", "xml2.2", "resolv.9", "xslt.1", "compression", "charset.1", "edit.3", "archive.2", "network",
    "iconv.2", "exslt.0", "form.5.4", "panel.5.4", "ncurses.5.4", "lzma.5", "tidy.A", "ffi", "mecab", "icucore.A", "objc.A", "z.1")]


# Denied to iOS apps. The import is renamed to start with Z, which only libMacShim (MacIpc.m) answers.
OWN = {"_" + n for n in ("semget semctl semop sem_open sem_close sem_unlink sem_post sem_wait sem_trywait shm_open "
                         "shm_unlink fork system popen pclose execv execvp posix_spawn dlopen dladdr _NSGetExecutablePath mmap dlsym exit _exit CreateSimpleProcess bind "
                         "connect IONotificationPortGetRunLoopSource malloc_zone_register malloc_zone_unregister malloc_get_all_zones "
                         "AudioObjectHasProperty AudioObjectGetPropertyData AudioObjectGetPropertyDataSize AudioObjectSetPropertyData "
                         "AudioObjectIsPropertySettable AudioObjectAddPropertyListener AudioObjectRemovePropertyListener "
                         "AudioObjectAddPropertyListenerBlock AudioObjectRemovePropertyListenerBlock AudioDeviceCreateIOProcID "
                         "AudioDeviceDestroyIOProcID AudioDeviceStart AudioDeviceStop AudioDeviceDuck "
                         "AudioHardwareAddPropertyListener AudioHardwareRemovePropertyListener AudioHardwareCreateAggregateDevice AudioHardwareDestroyAggregateDevice").split()}


def index():
    cache = macgap.HERE / "ios_index.pickle"
    macgap.ios_exports()
    import subprocess
    subprocess.check_output = lambda *a, **k: str(macgap.SDK)
    sys.path.insert(0, str(macgap.HERE / "src/macos-on-ios-public/tools"))
    import gap
    if cache.exists():
        idx = gap.IOSIndex.__new__(gap.IOSIndex)
        idx.direct, idx.reexports, idx.owners, idx.names = pickle.loads(cache.read_bytes())
        idx._tree = {}
        return idx
    idx = gap.IOSIndex()
    cache.write_bytes(pickle.dumps((idx.direct, idx.reexports, idx.owners, idx.names)))
    return idx


def thin(data):
    if data[:4] != bytes.fromhex("cafebabe"):
        return bytearray(data)
    for i in range(struct.unpack(">I", data[4:8])[0]):
        cpu, _, off, size, _ = struct.unpack(">5I", data[8 + i * 20:28 + i * 20])
        if cpu == 0x0100000C:
            return bytearray(data[off:off + size])
    raise SystemExit("no arm64 slice")


def uleb(v):
    out = b""
    while True:
        out += bytes([v & 127 | (128 if v > 127 else 0)])
        v >>= 7
        if not v:
            return out


def ordinal_op(n):
    return bytes([0x3E]) if n == FLAT else bytes([0x10 | n]) if n < 16 else b"\x20" + uleb(n)


def rebind(stream, choose):
    """Older bind opcodes, with each symbol's library and name replaced by choose(name, library number)."""
    out, p, ordinal, written = bytearray(), 0, 0, None

    def skip(q):
        while stream[q] & 128:
            q += 1
        return q + 1
    while p < len(stream):
        op, imm = stream[p] & 0xF0, stream[p] & 15
        if op == 0x10:
            ordinal, p = imm, p + 1
        elif op == 0x20:
            q = skip(p + 1)
            ordinal = sum((b & 127) << 7 * i for i, b in enumerate(stream[p + 1:q]))
            p = q
        elif op == 0x30:
            ordinal, p = -((16 - imm) % 16), p + 1
        elif op == 0x40:
            end = stream.index(0, p + 1)
            symbol, named, p = (stream[p:p + 1], stream[p + 1:end].decode()), None, end + 1
        else:
            q = p + 1
            if 0x90 <= op <= 0xC0:  # the library may be given after the name, so both are settled where they are used
                to, name = choose(symbol[1], ordinal)
                if to != written:
                    out += ordinal_op(to) if to > 0 else bytes([0x30 | to & 15])
                    written = to
                if name != named:
                    out += symbol[0] + name.encode() + b"\0"
                    named = name
            if op in (0x60, 0x70, 0x80, 0xA0):
                q = skip(q)
            elif op == 0xC0:
                q = skip(skip(q))
            elif op == 0xD0:
                raise SystemExit("threaded binds are not handled")
            out += stream[p:q]
            if op == 0 and written is not None and p + 1 < len(stream):
                written = None  # lazy entries are read one by one
            p = q
    return bytes(out)


def bound_in_stubs(b):
    """names called through a stub: functions, not data"""
    return {x.symbol.name for x in b.bindings if x.has_symbol and "LAZY" in str(getattr(x, "binding_class", ""))}


def convert_older(d, info, libs, idx, ours, path):
    """LC_DYLD_INFO files: the rewritten tables go where the old signature was."""
    lazy, need, flat = set(), set(), [0]

    def choose(name, ordinal):
        if name in OWN:
            flat[0] += 1
            need.add("_Z" + name[2:])
            return FLAT, "_Z" + name[2:]
        if not 1 <= ordinal <= len(libs):
            return ordinal, name
        lib = libs[ordinal - 1]
        if lib.split("/")[-1] in ours["files"] or idx.provides(lib, name):
            return ordinal, name
        flat[0] += 1
        if name not in idx.owners and name not in ours["exports"]:
            need.add(name)
        return FLAT, name

    def note(name, ordinal):
        lazy.add(name)
        return choose(name, ordinal)
    v = list(struct.unpack_from("<10I", d, info + 8))
    bind = rebind(bytes(d[v[2]:v[2] + v[3]]), choose)
    late = rebind(bytes(d[v[6]:v[6] + v[7]]), note)
    ncmds, cmds = struct.unpack_from("<2I", d, 16)
    off, linkedit = 32, None
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<2I", d, off)
        if cmd == 0x19 and d[off + 8:off + 18] == b"__LINKEDIT":
            linkedit = off
        if cmd == 0x1D:
            del d[struct.unpack_from("<I", d, off + 8)[0]:]
            d[off:32 + cmds] = d[off + size:32 + cmds] + bytes(size)
            struct.pack_into("<2I", d, 16, ncmds - 1, cmds - size)
            info -= size if info > off else 0
            linkedit -= size if linkedit and linkedit > off else 0
            break
        off += size
    for at, table in ((2, bind), (6, late)):
        d += bytes(-len(d) % 16)
        v[at], v[at + 1] = len(d), len(table)
        d += table
    d += bytes(-len(d) % 16)
    struct.pack_into("<10I", d, info + 8, *v)
    start = struct.unpack_from("<Q", d, linkedit + 40)[0]
    used = len(d) - start
    struct.pack_into("<Q", d, linkedit + 32, used + 0x3FFF & ~0x3FFF)
    struct.pack_into("<Q", d, linkedit + 48, used)
    ours.setdefault("data", set()).update(n for n in need if n not in lazy and not n.startswith("_OBJC_"))
    print("%-26s older format, %3d redirected, %3d for the shim, libraries to shim: %d" % (
        Path(path).name, flat[0], len(need), libs.count(SHIM)))
    return need


def convert(path, out, idx, ours):
    d = thin(Path(path).read_bytes())
    kind, ncmds = struct.unpack_from("<2I", d, 12)
    if kind == 2:  # a program becomes a library; its start is still in LC_MAIN
        struct.pack_into("<I", d, 12, 6)
        struct.pack_into("<I", d, 24, struct.unpack_from("<I", d, 24)[0] & ~0x200000 | 0x100000)
    off, libs, fixups, older = 32, [], None, None
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<2I", d, off)
        if cmd == 0x19 and d[off + 8:off + 18] == b"__PAGEZERO":
            struct.pack_into("<2Q", d, off + 24, 0x100000000 - 0x4000, 0x4000)
        if cmd == 0x0E:  # the dynamic linker's path makes room for the library's name
            struct.pack_into("<2I4I", d, off, LC_ID, size, 24, 1, 0x10000, 0x10000)
            d[off + 24:off + size] = b"helper".ljust(size - 24, b"\0")
            off += size
            continue
        if cmd & ~LC_REQ == 0x22:
            older = off
        if cmd == LC_BUILD:
            struct.pack_into("<3I", d, off + 8, 2, 16 << 16, 18 << 16)
        elif cmd in LOADS or cmd == LC_ID:
            at = struct.unpack_from("<I", d, off + 8)[0]
            old = d[off + at:off + size].split(b"\0")[0].decode()
            base = old.split("/")[-1]
            new = re.sub(r"\.framework/Versions/\w+/", ".framework/", old)
            if base in ours:
                new = "@rpath/" + ours[base]
            elif old.startswith("@") or new not in idx.names:
                new = SHIM if SHIM not in libs else next(
                    x for x in SPARE if x in idx.names and x not in libs and x.encode() not in d[32:32 + 0x4000])
                if new != SHIM:  # nothing is looked up in these, so they may be missing
                    struct.pack_into("<I", d, off, 0x18 | LC_REQ)
            if len(new) + 1 > size - at and cmd == LC_ID:
                new = old  # a library's own name is not looked up
            if len(new) + 1 > size - at:
                raise SystemExit("path does not fit: " + new)
            d[off + at:off + size] = new.encode().ljust(size - at, b"\0")
            if cmd != LC_ID:
                libs.append(new)
        elif cmd == LC_FIXUPS:
            fixups = struct.unpack_from("<I", d, off + 8)[0]
        off += size
    if fixups is None:
        need = convert_older(d, older, libs, idx, ours, path)
        (out / ours[Path(path).name]).write_bytes(d)
        return need
    imports_at, symbols_at, count, fmt = struct.unpack_from("<4I", d, fixups + 8)
    if fmt != 1:
        raise SystemExit("unexpected import format %d in %s" % (fmt, path))
    need, flat = set(), 0
    for i in range(count):
        p = fixups + imports_at + i * 4
        v = struct.unpack_from("<I", d, p)[0]
        ordinal, name_at = v & 0xFF, fixups + symbols_at + (v >> 9)
        name = bytes(d[name_at:d.index(b"\0", name_at)]).decode()
        if name in OWN:
            d[name_at + 1] = ord("Z")
            struct.pack_into("<I", d, p, (v & ~0xFF) | FLAT)
            need.add("_Z" + name[2:])
            flat += 1
            continue
        if not 1 <= ordinal <= len(libs):
            continue
        lib = libs[ordinal - 1]
        if lib.split("/")[-1] in ours["files"] or idx.provides(lib, name):
            continue
        struct.pack_into("<I", d, p, (v & ~0xFF) | FLAT)
        flat += 1
        if name not in idx.owners and name not in ours["exports"]:
            need.add(name)
    (out / ours[Path(path).name]).write_bytes(d)
    print("%-26s %5d imports, %3d redirected, %3d for the shim, libraries to shim: %d" % (
        Path(path).name, count, flat, len(need), libs.count(SHIM)))
    return need


if __name__ == "__main__":
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    files = sys.argv[2:]
    names = dict(f.split("=", 1) if "=" in f else (f, Path(f).name) for f in files)  # source=new-name
    files = list(names)
    ours = {Path(f).name: names[f] for f in files}
    ours["files"] = set(names.values())
    ours["exports"] = {s.name for f in files for s in macgap.arm64(f).exported_symbols}
    idx = index()
    # The SDK's lists are not exact for the phone: absent.txt holds what the app's own check found missing.
    absent, sdk, checks = set((macgap.HERE / "absent.txt").read_text().split()), idx.provides, set()

    def provides(lib, name):
        if name in absent or not sdk(lib, name):
            return False
        checks.add("%s %s" % (lib, name[1:]))
        return True
    idx.provides = provides
    idx.owners = {k: v for k, v in idx.owners.items() if k not in absent}
    need = set()
    for f in files:
        need |= convert(f, out, idx, ours)
    Path(out / "shim_symbols.txt").write_text("\n".join(sorted(need)) + "\n")
    Path(out / "shim_data.txt").write_text("\n".join(sorted(ours.get("data", ()))) + "\n")
    Path(out / "checks.txt").write_text("\n".join(sorted(checks)) + "\n")
    print("shim must supply", len(need))
