"""ctorsites.py <mach-o> <asm> <CMsgName...>: code around each place a message class is built"""
import re, sys, io, contextlib
sys.argv, want = sys.argv[:3], sys.argv[3:]
with contextlib.redirect_stdout(io.StringIO()):
    exec(open("C:/Users/kurt/ios-tools/outcmds.py").read())
page = {}
for i, l in enumerate(asm):
    m = re.search(r"adrp\s+(x\d+), .*; (0x[0-9a-f]+)", l)
    if m: page[m.group(1)] = int(m.group(2), 16); continue
    m = re.search(r"add\s+(x\d+), (x\d+), #(\d+)", l)
    if m and m.group(2) in page and vt.get(page[m.group(2)] + int(m.group(3))) in want:
        print("==", vt[page[m.group(2)] + int(m.group(3))])
        print("\n".join(x[:120] for x in asm[max(0, i - 12):i + 16]))
