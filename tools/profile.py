"""profile.py <part of a thread's name> [samples]: where a thread of the running app spends its time, from the phone's debugserver. The app goes on between
the samples. Translated code is told by the address of the program's own code; the log says which library is there."""
import bisect
import collections
import json
import random
import re
import select
import socket
import struct
import subprocess
import sys
import time

import jit_host as h

from phone import APP as BUNDLE
from stacks import symbols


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
        images = []
        text = r.ask('jGetLoadedDynamicLibrariesInfos:{"fetch_all_solibs":true}')
        text = re.sub(r"}(.)", lambda m: chr(ord(m[1]) ^ 0x20) if m[1] in "\x03\x04\n]" else m[0], text)
        for m in re.finditer(r'"load_address":(\d+).*?"pathname":"([^"]+)"', text):
            images.append((int(m[1]), m[2].rsplit("/", 1)[-1]))
        images.sort()
        starts = [a for a, _ in images]
        ours = symbols("wine/out/libwindows.dylib")
        values = [v for v, _ in ours]

        def name(pc, exact=True):
            pc &= 0xFFFFFFFFFF
            i = bisect.bisect(starts, pc) - 1
            if i < 0 or pc - starts[i] > 1 << 28:
                return f"{pc:x}"
            if images[i][1] == "libwindows.dylib":
                j = bisect.bisect(values, pc - starts[i]) - 1
                return ours[j][1] + (f"+{pc - starts[i] - values[j]:x}" if exact else "")
            return f"{images[i][1]}+{pc - starts[i]:x}"

        ids, more = [], r.ask("qfThreadInfo")
        while more[:1] == "m":
            ids += more[1:].split(",")
            more = r.ask("qsThreadInfo")
        names = {}
        for t in ids:
            got = r.ask(f"qThreadStopInfo{t}")
            said = re.search(r"(hex)?name:([^;]+);", got)
            names[t] = (bytes.fromhex(said[2]).decode(errors="replace") if said[1] else said[2]) if said else ""
        wanted = [t for t in ids if sys.argv[1] in names[t]]
        print(len(wanted), "of", len(ids), "threads")
        if not wanted:
            print(*sorted(set(names.values())))
        hits, chains = collections.Counter(), collections.Counter()
        for _ in range(int((sys.argv[2:] or [40])[0]) if wanted else 0):
            for t in wanted:
                def reg(n):
                    got = r.ask(f"p{n:x};thread:{t};")
                    return struct.unpack("<Q", bytes.fromhex(got[:16]))[0] if re.fullmatch(r"[0-9a-f]{16,}", got) else 0
                pc, back, frame = reg(0x20), reg(0x1E), reg(0x1D)
                where = name(pc)
                if 0x7000000000 <= pc < 0x7020000000:
                    rip = r.memory(reg(0x1C) + 0x18, 8)
                    where = f"code {pc:x}" + (f" of {struct.unpack('<Q', rip)[0]:x}" if len(rip) == 8 else "")
                hits[where] += 1
                chain = [where if where[:4] == "code" else name(pc, False), name(back, False)]
                for _ in range(14):
                    pair = r.memory(frame, 16) if frame else b""
                    if len(pair) != 16:
                        break
                    following, back = struct.unpack("<QQ", pair)
                    if not back:
                        break
                    chain.append(name(back, False))
                    if following <= frame:
                        break
                    frame = following
                chains[" < ".join(chain)] += 1
            end, going = time.time() + 0.03 + random.random() * 0.1, "c"
            while going:
                r.sock.sendall(h.packet(going))
                if not select.select([r.sock], [], [], max(end - time.time(), 0))[0]:
                    r.sock.sendall(bytes([3]))
                stop = r.read()
                going = "" if stop[:3] in ("T02", "T11", "T13") else "C" + stop[1:3]  # a signal of the program's own
        for c, n in hits.most_common(40):
            print("%4d  %s" % (n, c))
        print()
        for c, n in chains.most_common(30):
            print("%4d  %s" % (n, c[:420]))
        print(r.ask("D"))
    finally:
        server.terminate()


main()
