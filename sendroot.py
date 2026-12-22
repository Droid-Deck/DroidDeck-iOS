import socket, time, sys
s = socket.create_connection(("127.0.0.1", 2223)); t = time.time(); n = 0; last = t
with open(sys.argv[1], "rb") as f:
    while chunk := f.read(1 << 18):
        s.sendall(chunk); n += len(chunk)
        if time.time() - last > 5:
            last = time.time(); print(f"{n >> 20} MB, {n / (last - t) / 1e6:.1f} MB/s", flush=True)
s.shutdown(socket.SHUT_WR); print("sent", n >> 20, "MB in", round(time.time() - t), "s", flush=True)
s.settimeout(600)
try: s.recv(1)
except Exception as e: print(e)
