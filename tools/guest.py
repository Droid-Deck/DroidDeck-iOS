"""guest.py <madeira-log.txt> [samples]: what a 32-bit Windows program does: its threads' call stacks, read from the running app several times.

The registers (eax ecx edx ebx esp ebp esi edi) are those of the last system call or call into the emulator. Return addresses are found by looking for them on the emulated stack: one is what follows a call instruction in a loaded module."""
import re
import socket
import subprocess
import sys
import time

import jit_host as h

from phone import APP

log = open(sys.argv[1], errors="replace").read()
samples = int(sys.argv[2]) if len(sys.argv) > 2 else 5
base = max(int(m, 16) for m in re.findall(r"slot \d B=0x([0-9a-f]+) bound", log))
modules = {}
for name, at in re.findall(r"Load module (\S+) \(.*?\): ([0-9A-F]+)", log):
    if base <= int(at, 16) < base + (1 << 32):
        modules[int(at, 16) - base] = name
starts = sorted(modules)
tebs = sorted({int(m, 16) for m in re.findall(r"teb=(?:0x)?([0-9a-f]{10})\b", log) if base < int(m, 16) < base + (1 << 32)})


def place(a):
    before = [s for s in starts if s <= a]
    return f"{modules[before[-1]]}+{a - before[-1]:x}" if before and a - before[-1] < 0x800000 else None


def number(data):
    return int.from_bytes(data, "little")


pid = int(re.findall("[0-9]+", subprocess.run([h.PMD3, "developer", "dvt", "process-id-for-bundle-id", "--userspace", APP], capture_output=True, text=True).stdout)[-1])
server = subprocess.Popen([h.PMD3, "developer", "debugserver", "start-server", "--userspace", "--local-port", str(h.PORT)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
try:
    r = h.Remote(h.connect(server))
    r.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    r.sock.settimeout(60)
    r.sock.sendall(b"+")
    r.ask("QStartNoAckMode")
    r.ack = False
    print(r.ask(f"vAttach;{pid:x}")[:12], len(tebs), "threads known")
    for sample in range(samples):
        for t in tebs:
            state = number(r.memory(t + 0x1480 + 14 * 8, 8))  # FEX's slot in the thread's TLS
            own = r.memory(state, 0x400) if state > 1 << 32 else b""
            words = [number(own[i:i + 8]) for i in range(0, len(own), 8)]
            frame = next((v for v in words if state <= v < state + 0x4000 and not v & 63), 0)
            cpu = r.memory(frame, 160) if frame else b""
            if len(cpu) < 160:
                continue
            eip, esp = number(cpu[24:32]), number(cpu[64:72])
            stack = r.memory(base + esp, 0x800) or r.memory(base + esp, 0x100)
            calls = []
            for i in range(0, len(stack) - 3, 4):
                a = number(stack[i:i + 4])
                if a > 0x10000 and place(a):
                    code = r.memory(base + a - 7, 7)
                    if len(code) == 7 and (code[2] == 0xE8 or any(code[k] == 0xFF and code[k + 1] & 0x38 == 0x10 for k in (1, 4, 5))):
                        calls.append(place(a))
            print(f"{sample} {t - base:x}: at {place(eip) or hex(eip)}, registers {" ".join(f"{number(cpu[32 + 8 * i:36 + 8 * i]):x}" for i in range(8))} < " + " < ".join(calls[:24]))
        if sample + 1 < samples:
            r.sock.sendall(h.packet("c"))
            time.sleep(.21)
            r.sock.sendall(b"\x03")
            r.read()
    print(r.ask("D"))
finally:
    server.terminate()
