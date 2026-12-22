import os, mmap, fcntl, resource
for d in ("/dev/shm", "/tmp"):
    p = d + "/shmtest"
    for name, fn in (("open", lambda: os.open(p, os.O_RDWR | os.O_CREAT, 0o666)), ("ftruncate", lambda: os.ftruncate(fd, 65536)),
                     ("fchmod", lambda: os.fchmod(fd, 0o666)), ("mmap", lambda: mmap.mmap(fd, 65536)), ("flock", lambda: fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)),
                     ("lockf", lambda: fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)), ("unlink", lambda: os.unlink(p))):
        try:
            r = fn(); fd = r if name == "open" else fd; print(d, name, "ok")
        except OSError as e: print(d, name, "FAIL", e)
