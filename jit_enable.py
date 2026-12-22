"""Attach the iPhone's debugserver to a running process, then detach, which leaves JIT allowed on iOS 17-18.

Usage: jit_enable.py <pid | bundle id> [hold-seconds]
A bundle id is launched suspended first, so JIT is allowed before the app's first instruction.
"""
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PORT = 23946
ENV = [e for e in os.environ.get("LAUNCH_ENV", "").split() if e]


def packet(body: str) -> bytes:
    return f"${body}#{sum(body.encode()) & 0xFF:02x}".encode()


class Remote:
    def __init__(self, sock):
        self.sock = sock
        self.buf = b""
        self.ack = True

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
            data = self.sock.recv(4096)
            if not data:
                raise ConnectionError("debugserver closed the connection")
            self.buf += data

    def ask(self, body: str) -> str:
        self.sock.sendall(packet(body))
        return self.read()


def connect(server):
    deadline = time.time() + 30
    while time.time() < deadline:
        if server.poll() is not None:
            raise SystemExit("debugserver forward exited: " + server.stdout.read()[-600:])
        try:
            return socket.create_connection(("127.0.0.1", PORT), 2)
        except OSError:
            time.sleep(0.5)
    raise SystemExit("debugserver did not start listening")


def launch_suspended(bundle: str) -> int:
    result = subprocess.run(
        [str(HERE / "venv/Scripts/pymobiledevice3.exe"), "developer", "dvt", "launch", "--userspace",
         "--suspended", "--kill-existing", *(x for e in ENV for x in ("--env", e)), bundle],
        capture_output=True, text=True, timeout=40)
    found = re.search(r"pid (\d+)", result.stdout + result.stderr)
    if not found:
        raise SystemExit("launch failed: " + (result.stdout + result.stderr)[-500:])
    print("launched suspended, pid", found[1])
    return int(found[1])


def main():
    pid = int(sys.argv[1]) if sys.argv[1].isdigit() else launch_suspended(sys.argv[1])
    hold = float(sys.argv[2]) if len(sys.argv) > 2 else 0
    server = subprocess.Popen(
        [str(HERE / "venv/Scripts/pymobiledevice3.exe"), "developer", "debugserver", "start-server",
         "--userspace", "--local-port", str(PORT)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        sock = connect(server)
        sock.settimeout(25)
        remote = Remote(sock)
        sock.sendall(b"+")
        print("no-ack:", remote.ask("QStartNoAckMode"))
        remote.ack = False
        reply = remote.ask(f"vAttach;{pid:x}")
        print("attach:", reply[:80])
        if not reply.startswith(("T", "S")):
            raise SystemExit("attach refused")
        if hold:
            sock.sendall(packet("c"))
            time.sleep(hold)
            sock.sendall(b"\x03")
            print("stopped:", remote.read()[:40])
        print("detach:", remote.ask("D"))
    finally:
        server.terminate()


if __name__ == "__main__":
    main()
