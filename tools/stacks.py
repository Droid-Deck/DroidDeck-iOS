"""stacks.py [text ...]: where every thread of the running app is, from the phone's debugserver. The app goes on afterwards.

[n] is the system call that the thread is in (-n: a Mach trap, less one). With text, only threads with one of these words in their stack. Names of functions are known for our own library (wine/out)."""
import bisect
import json
import re
import socket
import struct
import subprocess
import sys

import jit_host as h

from phone import APP as BUNDLE


def symbols(path):
    d = open(path, "rb").read()
    o, out = 32, []
    for _ in range(struct.unpack_from("<I", d, 16)[0]):
        cmd, size = struct.unpack_from("<II", d, o)
        if cmd == 2:
            at, n, strings, _ = struct.unpack_from("<4I", d, o + 8)
            for i in range(n):
                name, kind, _, _, value = struct.unpack_from("<IBBHQ", d, at + 16 * i)
                if kind & 0x0E == 0x0E and not kind & 0xE0:
                    s = strings + name
                    out.append((value, d[s:d.index(b"\0", s)].decode(errors="replace")))
        o += size
    return sorted(out)


def main():
    processes = subprocess.run([h.PMD3, "developer", "dvt", "process-id-for-bundle-id", "--userspace", BUNDLE], capture_output=True, text=True).stdout
    pid = int(re.findall(r"\d+", processes)[-1])
    server = subprocess.Popen([h.PMD3, "developer", "debugserver", "start-server", "--userspace", "--local-port", str(h.PORT)],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        r = h.Remote(h.connect(server))
        r.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        r.sock.settimeout(60)
        r.sock.sendall(b"+")
        r.ask("QStartNoAckMode")
        r.ack = False
        r.ask("QThreadSuffixSupported")
        reply = r.ask(f"vAttach;{pid:x}")
        if reply[:1] not in "TS":
            raise SystemExit("attach refused: " + reply[:200])
        images = json.loads(r.ask('jGetLoadedDynamicLibrariesInfos:{"fetch_all_solibs":true}').replace("}]", "}"))["images"] if False else []
        text = r.ask('jGetLoadedDynamicLibrariesInfos:{"fetch_all_solibs":true}')
        text = re.sub(r"}(.)", lambda m: chr(ord(m[1]) ^ 0x20) if m[1] in "\x03\x04\n]" else m[0], text)
        for m in re.finditer(r'"load_address":(\d+).*?"pathname":"([^"]+)"', text):
            images.append((int(m[1]), m[2].rsplit("/", 1)[-1]))
        images.sort()
        starts = [a for a, _ in images]
        try:
            ours = symbols("wine/out/libwindows.dylib")
        except OSError:
            ours = []
        values = [v for v, _ in ours]

        def name(pc):
            pc &= 0xFFFFFFFFFF
            i = bisect.bisect(starts, pc) - 1
            if i < 0 or pc - starts[i] > 1 << 28:
                return f"{pc:x}"
            where = f"{images[i][1]}+{pc - starts[i]:x}"
            if images[i][1] == "libwindows.dylib" and values:
                j = bisect.bisect(values, pc - starts[i]) - 1
                where = f"{ours[j][1]}+{pc - starts[i] - values[j]:x}"
            return where

        ids, more = [], r.ask("qfThreadInfo")
        while more[:1] == "m":
            ids += more[1:].split(",")
            more = r.ask("qsThreadInfo")
        print(len(ids), "threads,", len(images), "libraries")
        for t in ids:
            def reg(n):
                got = r.ask(f"p{n:x};thread:{t};")
                return struct.unpack("<Q", bytes.fromhex(got[:16]))[0] if re.fullmatch(r"[0-9a-f]{16,}", got) else 0
            frame, pcs = reg(0x1D), [reg(0x20), reg(0x1E)]
            for _ in range(30):
                pair = r.memory(frame, 16) if frame else b""
                if len(pair) != 16:
                    break
                following, back = struct.unpack("<QQ", pair)
                if not back:
                    break
                pcs.append(back)
                if following <= frame:
                    break
                frame = following
            before = r.memory((pcs[0] & 0xFFFFFFFFFF) - 8, 8)  # mov x16, #number; svc
            call = struct.unpack("<II", before) if len(before) == 8 else (0, 0)
            number = (call[0] >> 5 & 0xFFFF) * (1 if call[0] >> 23 == 0x1A5 else -1)
            what = f"[{number}] " if call[1] & 0xFFE0001F == 0xD4000001 else ""
            line = f"{t}: {what}" + " < ".join(name(p) for p in pcs)
            if len(sys.argv) < 2 or any(w in line for w in sys.argv[1:]):
                print(line)
        print(r.ask("D"))
    finally:
        server.terminate()


if __name__ == "__main__":
    main()
