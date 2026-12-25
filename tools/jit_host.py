"""Start the app with the iPhone's debugserver attached and do for it what iOS lets only a debugger do.

Usage: jit_host.py <bundle id> [wait]  runs until the app ends or asks to be left alone
wait: ends the app if it runs, and attaches when it is opened on the iPhone

From iOS 26 on, code that is not signed runs only from pages that a debugger has written to, so attaching once is no longer enough.
The app asks with "brk #0xf00d" and a number in x16 (shell.m):
  0  detach
  1  approve x1 bytes of code pages at x0, or at a new place if x0 is 0; answers the place
  2  an addition to StikDebug's own script; nothing to do here
  3  copy x1 bytes from x2 over code at x0; answers x0
On the phone, StikDebug does the same with logs/unlock.js.
A crash is shown here (registers and callers) and then handed to the app.
"""
import asyncio
import os
import re
import select
import signal
import socket
import struct
import subprocess
import sys
import time
from pathlib import Path

from phone import UDID

HERE = Path(__file__).resolve().parent.parent
PMD3 = str(HERE / "venv/Scripts/pymobiledevice3.exe")
PORT = 23946
PAGE = 0x4000
BURST = 512  # requests sent before their answers are read; keeps both sides' socket buffers from filling up
ENV = [e for e in os.environ.get("LAUNCH_ENV", "").split() if e]


def say(*what):
    print(time.strftime("%H:%M:%S"), *what, flush=True)


def packet(body: str) -> bytes:
    return f"${body}#{sum(body.encode()) & 0xFF:02x}".encode()


class Remote:
    def __init__(self, sock):
        self.sock, self.buf, self.ack = sock, b"", True

    def read(self) -> str:
        while True:
            start = self.buf.find(b"$")
            end = self.buf.find(b"#", start + 1) if start >= 0 else -1
            if end >= 0 and len(self.buf) >= end + 3:
                body = self.buf[start + 1:end]
                self.buf = self.buf[end + 3:]
                if self.ack:
                    self.sock.sendall(b"+")
                return body.decode(errors="replace")
            data = self.sock.recv(1 << 16)
            if not data:
                raise ConnectionError("debugserver closed the connection")
            self.buf += data

    def ask(self, body: str) -> str:
        self.sock.sendall(packet(body))
        return self.read()

    def ask_all(self, bodies) -> list:
        answers = []
        for i in range(0, len(bodies), BURST):
            part = bodies[i:i + BURST]
            self.sock.sendall(b"".join(map(packet, part)))
            answers += [self.read() for _ in part]
        return answers

    def memory(self, at: int, size: int) -> bytes:
        got = self.ask(f"m{at:x},{size:x}")
        return bytes.fromhex(got) if len(got) == size * 2 and not got.startswith("E") else b""

    def approve(self, at: int, size: int) -> bool:
        started = time.time()
        pages = range(at & ~(PAGE - 1), at + size, PAGE)
        # One write to the last byte of a page and the first of the next takes half the time of two. New memory only, so nothing is lost.
        writes = [f"M{p + PAGE - 1:x},2:0000" if p + PAGE in pages else f"M{p:x},1:00" for p in pages[::2]]
        bad = sum(a != "OK" for a in self.ask_all(writes))
        if bad or len(pages) > 1000:
            say(f"approved {len(pages) - bad} of {len(pages)} pages at {at:x} in {time.time() - started:.2f} s")
        return not bad

    def copy(self, to: int, size: int, source: int) -> bool:
        data = self.memory(source, size)
        answer = self.ask(f"M{to:x},{size:x}:{data.hex()}") if data else "cannot read the source"
        say(f"changed {size} bytes at {to:x}: {answer}")
        return answer == "OK" and self.memory(to, size) == data


def connect(server):
    deadline = time.time() + 90
    while time.time() < deadline:
        if server.poll() is not None:
            raise SystemExit("debugserver forward exited: " + server.stdout.read()[-600:])
        try:
            return socket.create_connection(("127.0.0.1", PORT), 2)
        except OSError:
            time.sleep(0.2)
    raise SystemExit("debugserver did not start listening")


def launch_suspended(bundle: str) -> int:
    result = subprocess.run(
        [PMD3, "developer", "dvt", "launch", "--userspace", "--suspended", "--kill-existing",
         *(x for e in ENV for x in ("--env", e)), bundle], capture_output=True, text=True, timeout=120)
    found = re.search(r"pid (\d+)", result.stdout + result.stderr)
    if not found:
        raise SystemExit("launch failed: " + (result.stdout + result.stderr)[-500:])
    return int(found[1])


async def opened(bundle: str) -> int:
    from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
    from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl

    async with UserspaceRsdTunnel(serial=UDID) as rsd, DvtProvider(rsd) as dvt, ProcessControl(dvt) as processes:
        old = await processes.process_identifier_for_bundle_identifier(bundle)
        if old:
            await processes.kill(old)
        say("waiting for the app to be opened")
        while (pid := await processes.process_identifier_for_bundle_identifier(bundle)) in (0, old):
            await asyncio.sleep(0.2)
        return pid


def show_crash(remote, stop, regs):
    where = {n: regs.get(n, 0) for n in (0x20, 0x1E, 0x1D, 0x1F)}
    say("stopped:", re.sub(r"\b[0-9a-f]{2}:[0-9a-f]{16};", "", stop)[:300])
    say("registers:", " ".join(f"x{n}={regs[n]:x}" for n in range(29) if n in regs))
    callers, frame = [where[0x20], where[0x1E]], where[0x1D]
    while frame and len(callers) < 24:
        pair = remote.memory(frame, 16)
        if len(pair) != 16:
            break
        following, back = struct.unpack("<QQ", pair)
        if not back:
            break
        callers.append(back & 0xFFFFFFFFF)
        if following <= frame:
            break
        frame = following
    say("callers:", " ".join(f"{c:x}" for c in callers))


def serve(remote):
    """Answers requests until the app ends. Returns what ended it."""
    stop, last, repeats = remote.ask("c"), None, 0
    while True:
        if stop[:1] in "WX":
            return f"the app ended ({stop[:12]})"
        thread = re.search(r"thread:([0-9a-f]+);", stop)
        regs = {int(n, 16): struct.unpack("<Q", bytes.fromhex(v))[0] for n, v in re.findall(r"\b([0-9a-f]{2}):([0-9a-f]{16});", stop)}
        if not thread or 0x20 not in regs:
            say("not understood:", stop[:200])
            stop = remote.ask("c")
            continue
        thread, pc = thread[1], regs[0x20]
        code = remote.memory(pc, 4)
        if code == struct.pack("<I", 0xD4200000 | 0xF00D << 5):
            what, at, size, source = (regs.get(n, 0) for n in (16, 0, 1, 2))
            if what == 1 and not at and size:
                got = remote.ask(f"_M{size:x},rx")
                at = int(got, 16) if re.fullmatch(r"[0-9a-f]+", got) else 0
            done = bool(at or not what) and {0: lambda: True, 1: lambda: remote.approve(at, size), 2: lambda: True, 3: lambda: remote.copy(at, size, source)}.get(what, lambda: False)()
            remote.ask(f"P20={struct.pack('<Q', pc + 4).hex()};thread:{thread};")
            remote.ask(f"P0={struct.pack('<Q', at if done else 0).hex()};thread:{thread};")
            if not what:
                remote.ask("D")
                return "the app asked to be left alone"
            stop = remote.ask("c")
            continue
        kind = int((re.search(r"metype:([0-9a-f]+);", stop) or [0, "0"])[1], 16)
        data = [int(x, 16) for x in re.findall(r"medata:(?:0x)?([0-9a-f]+);", stop)]
        if kind == 11:  # a notice about memory or CPU use, not a fault
            say("notice:", [hex(d) for d in data])
            stop = remote.ask("c")
            continue
        if kind == 5 and len(data) > 1:
            number = data[1]
        else:
            number = {1: 11 if data[:1] == [1] else 10, 2: 4, 3: 8, 6: 5}.get(kind, 11)
        repeats = repeats + 1 if last == (thread, pc) else 0
        last = (thread, pc)
        if not repeats:
            show_crash(remote, stop, regs)
        if repeats > 4:
            remote.sock.sendall(packet("k"))
            return "the app crashed"
        stop = remote.ask(f"vCont;C{number:02x}:{thread};c")
        if stop[:1] not in "TSWX":
            stop = remote.ask(f"C{number:02x}")


def main():
    pid = 0 if sys.argv[2:] == ["wait"] else launch_suspended(sys.argv[1])
    server = subprocess.Popen([PMD3, "developer", "debugserver", "start-server", "--userspace", "--local-port", str(PORT)],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        remote = Remote(connect(server))
        remote.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        remote.sock.settimeout(60)
        remote.sock.sendall(b"+")
        remote.ask("QStartNoAckMode")
        remote.ack = False
        pid = pid or asyncio.run(opened(sys.argv[1]))
        reply = remote.ask(f"vAttach;{pid:x}")
        if reply[:1] not in "TS":
            raise SystemExit("attach refused: " + reply[:200])
        remote.ask("QPassSignals:" + ";".join(f"{s:x}" for s in range(1, 32) if s not in (4, 5, 6, 8, 10, 11)))
        say("attached to", pid)
        remote.sock.settimeout(None)
        say(serve(remote))
    except ConnectionError as e:
        say(e)
    finally:
        server.terminate()


if __name__ == "__main__":
    main()
