"""state.py <link map> <out>: where the variables of Wine's parts are in the library, as lines of "offset size", and where their code is, with "code" before it (Session.m)."""
import re
import sys

OURS = re.compile(r"libntdll_unix\.a|libwin32u_unix\.a|libwineserver\.a|obj-steam/lib\.a|/mesa-ios/obj/|libMoltenVK\.a|lib(gnutls|hogweed|nettle|gmp)\.a|/(WineProcessBridge|WineServerBridge)\.m\.o|/(JITAllocator|wine_stubs)\.c\.o")
files, sections, texts, runs, part = {}, [], [], [], ""
for line in open(sys.argv[1], encoding="utf8", errors="replace"):
    if line.startswith("# ") and line[2:].split(":")[0] in ("Object files", "Sections", "Symbols", "Dead Stripped Symbols"):
        part = line[2:].split(":")[0]
        continue
    if line.startswith("#"):
        continue
    if part == "Object files" and (m := re.match(r"\[ *(\d+)\] (.*)", line)):
        files[int(m[1])] = bool(OURS.search(m[2]))
    elif part == "Sections":
        at, size, segment, section = line.split()
        if segment.startswith("__DATA") and section in ("__data", "__bss", "__common"):
            sections.append((int(at, 16), int(at, 16) + int(size, 16)))
        elif section == "__text":
            texts.append((int(at, 16), int(at, 16) + int(size, 16)))
    elif part == "Symbols" and (m := re.match(r"0x(\w+)\t0x\w+\t\[ *(\d+)\]", line)):
        runs.append((int(m[1], 16), int(m[2])))
runs.sort(key=lambda r: r[0])


def places(sections):
    out = []
    for start, end in sections:
        inside = [r for r in runs if start <= r[0] < end]
        for i, (at, file) in enumerate(inside):
            to = inside[i + 1][0] if i + 1 < len(inside) else end
            if not files[file] or to == at:
                continue
            if out and out[-1][1] == at:
                out[-1][1] = to
            else:
                out.append([at, to])
    return out


out, code = places(sections), places(texts)
assert any(files.values()) and out and 0 < len(code) <= 16, len(code)
open(sys.argv[2], "w", newline="\n").write("".join(f"{a:x} {b - a:x}\n" for a, b in out) + "".join(f"code {a:x} {b - a:x}\n" for a, b in code))
print(f"variables: {sum(b - a for a, b in out) >> 10} KB in {len(out)} places")
