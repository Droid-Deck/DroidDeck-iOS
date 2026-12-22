"""jsgrep.py <dir> <before> <after> <max> <text...>: show text around plain matches in minified JavaScript"""
import sys
from pathlib import Path

root, before, after, most = Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
files = [(p.name, p.read_text("utf-8", "replace")) for p in sorted(root.glob("*.js"))]
sys.stdout.reconfigure(encoding="utf-8")
for text in sys.argv[5:]:
    shown = 0
    print("=====", text)
    for name, s in files:
        at = -1
        while shown < most and (at := s.find(text, at + 1)) >= 0:
            print("[%s @%d] %s\n" % (name, at, s[max(0, at - before):at + after].replace("\n", " ")))
            shown += 1
