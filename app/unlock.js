// For StikDebug, which gets this script with the request to unlock the app (Setup.m). It attaches to the app and does what the app asks for with
// "brk #0xf00d" and a number in x16 (shell.m) until the app lets it go, a few seconds later. jit_host.py does the same from a PC.
const le = h => BigInt("0x" + h.match(/../g).reverse().join(""));
const back = n => n.toString(16).padStart(16, "0").match(/../g).reverse().join("");
const hex = n => n.toString(16);
// StikDebug's prepare_memory_region writes 9 hex digits of each address and reports success for what it wrote elsewhere, so memory above 64 GB is
// written to here: the last byte of a page and the first of the next one in one request, which is half as many requests as one for each page.
const approve = (at, size) => {
    if (at + size <= 1n << 36n) return prepare_memory_region(at, size), true;
    for (let page = at; page < at + size; page += 0x8000n) {
        const two = page + 0x4000n < at + size;
        if (send_command("M" + hex(two ? page + 0x3fffn : page) + (two ? ",2:6969" : ",1:69")) !== "OK") return false;
    }
    return true;
};
log("attach: " + send_command("vAttach;" + hex(get_pid())));
for (let done = false; !done;) {
    const stop = send_command("c");
    if (!stop || /^[WXE]/.test(stop)) { log("ended: " + stop); break; }
    const reg = n => { const m = new RegExp("[;:]" + n + ":([0-9a-f]{16});").exec(stop); return m ? le(m[1]) : 0n; };
    const thread = /thread:([0-9a-f]+);/.exec(stop), pc = reg("20");
    if (!thread || !pc) continue;
    const id = thread[1];
    if (send_command("m" + hex(pc) + ",4") !== "a0013ed4") {
        send_command("vCont;S" + stop.substr(1, 2) + ":" + id);
        continue;
    }
    const what = reg("10"), size = reg("01"), from = reg("02");
    let at = reg("00");
    if (what === 1n) {
        if (!at) at = BigInt("0x" + send_command("_M" + hex(size) + ",rx"));
        if (!approve(at, size)) at = 0n;
    } else if (what === 3n) {
        const bytes = send_command("m" + hex(from) + "," + hex(size));
        if (send_command("M" + hex(at) + "," + hex(size) + ":" + bytes) !== "OK") at = 0n;
    }
    send_command("P20=" + back(pc + 4n) + ";thread:" + id + ";");
    send_command("P0=" + back(at) + ";thread:" + id + ";");
    if (what === 0n) { log("detach: " + send_command("D")); done = true; }
}
