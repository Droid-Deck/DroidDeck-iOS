"""rellinks.py [dir...]: inside the Debian root, rewrite absolute symlinks as relative ones"""
import os, sys
done = 0
for top in sys.argv[1:] or ["/"]:
    for base, dirs, files in os.walk(top):
        if base == "/":
            dirs[:] = [d for d in dirs if d not in ("proc", "sys", "dev", "deb")]
        for name in dirs + files:
            path = os.path.join(base, name)
            if os.path.islink(path):
                target = os.readlink(path)
                if target.startswith("/") and not target.startswith(("/proc", "/dev", "/sys")):
                    st = os.lstat(path)
                    os.unlink(path); os.symlink(os.path.relpath(target, os.path.realpath(base)), path)
                    os.lchown(path, st.st_uid, st.st_gid); done += 1
print("rewritten", done)
