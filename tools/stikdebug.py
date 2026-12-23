"""StikDebug's scripts against the iPhone's real debugserver: stikdebug.py <bundle id> <script.js> [seconds]
Node runs the script; its send_command and prepare_memory_region are answered from here as StikDebug does (JSDebugSupport.swift)."""
import socket
import subprocess
import sys
import threading

import jit_host as j

NODE = r"""
const fs = require("fs"), vm = require("vm");
function line() { let b = Buffer.alloc(1), s = []; for (;;) { let n; try { n = fs.readSync(0, b, 0, 1); } catch (e) { if (e.code === "EAGAIN") continue; throw e; } if (!n) process.exit(0); if (b[0] === 10) break; s.push(b[0]); } return Buffer.from(s).toString(); }
const say = s => fs.writeSync(1, s + "\n");
const c = vm.createContext({ get_pid: () => +process.argv[2], hasTXM: () => true,
  log: s => say("L" + String(s).slice(0, 150).replace(/\n/g, " ")),
  send_command: s => { say("C" + s); return line(); },
  prepare_memory_region: (a, n) => { say("P" + BigInt(a) + " " + BigInt(n)); return line(); } });
try { vm.runInContext(fs.readFileSync(process.argv[1], "utf8"), c); say("Lthe script ended"); } catch (e) { say("Lthe script failed: " + e); }
say("E");
"""


def main():
    bundle, script, seconds = sys.argv[1], sys.argv[2], float(sys.argv[3]) if len(sys.argv) > 3 else 20
    pid = j.launch_suspended(bundle)
    server = subprocess.Popen([j.PMD3, "developer", "debugserver", "start-server", "--userspace", "--local-port", str(j.PORT)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    r = j.Remote(j.connect(server))
    r.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    r.sock.sendall(b"+")
    r.ask("QStartNoAckMode")
    r.ack = False
    node = subprocess.Popen(["node", "-e", NODE, script, str(pid)], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    threading.Timer(seconds, lambda: (node.kill(), server.terminate())).start()
    asked = {}
    try:
        for raw in node.stdout:
            s = raw.decode(errors="replace").rstrip("\n")
            if s[0] == "E":
                break
            if s[0] == "L":
                if not any(k in s for k in ("instruction at", "Handling", "brkResponse", "BRK imm", "pcPlus4", "putX0", "prepareJIT", "Skipping: ", "Continuing")):
                    print("script:", s[1:])
                continue
            if s[0] == "C":
                k = s[1:2]
                asked[k] = asked.get(k, 0) + 1
                a = r.ask(s[1:])
                if k == "M":
                    print("write", s[1:40], "->", a)
            else:
                at, n = map(int, s[1:].split())
                a = "OK"
                asked["prepare"] = asked.get("prepare", 0) + 1
                r.ask_all([f"M{p:x},1:69" for p in range(at, at + n, j.PAGE)])
            node.stdin.write(a.encode() + b"\n")
            node.stdin.flush()
    except (ConnectionError, OSError, IndexError) as e:
        print("ended:", type(e).__name__)
    print("requests:", asked)
    server.terminate()


main()
