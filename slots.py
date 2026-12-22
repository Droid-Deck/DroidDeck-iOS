"""slots.py <arm64 steamclient.dylib> [name...]: method order of IClientUser, read from the library's own name table"""
import re
import sys

raw = open(sys.argv[1], "rb").read()
want = sys.argv[2:] or ["LogOn", "BLoggedOn", "LogOff", "BHasCachedCredentials", "SetAccountNameForCachedCredentialLogin",
                        "SetLoginInformation", "SetLoginToken", "GetAccountName", "GetSteamID"]
NUL = bytes(1)
for m in re.finditer(rb"[0-9A-Za-z_]*IClientUser[A-Z]?[0-9A-Za-z_]*", raw):
    if m.group() in (b"11IClientUser", b"IClientUser") or b"InterfaceMapBaseI11IClientUserE" in m.group():
        print(hex(m.start()), m.group().decode()[:90])


def names_around(pos):
    """Run of identifier strings containing pos, as a list."""
    ident = re.compile(rb"[A-Za-z_][A-Za-z0-9_]{2,80}$")
    start = pos
    while True:
        prev_end = start - 1
        while prev_end > 0 and raw[prev_end] == 0:
            prev_end -= 1
        s = raw.rfind(NUL, 0, prev_end + 1) + 1
        if not ident.match(raw[s:prev_end + 1]):
            break
        start = s
    out, p = [], start
    while len(out) < 500:
        while raw[p] == 0:
            p += 1
        e = raw.find(NUL, p)
        if not ident.match(raw[p:e]):
            break
        out.append(raw[p:e].decode())
        p = e + 1
    return start, out


for m in re.finditer(rb"\x00SetLoginToken\x00", raw):
    start, names = names_around(m.start() + 1)
    before = raw[max(0, start - 80):start]
    print("\nrun at", hex(start), "of", len(names), "names; before it:", before)
    print("first:", names[:6], "last:", names[-3:])
    for w in want:
        print("  %-42s %s" % (w, [i for i, n in enumerate(names) if n == w]))
