import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {readFileSync} from "node:fs";
import vm from "node:vm";

const run = vm.runInThisContext(readFileSync("app/win64.js", "utf8") + "\nrunWindows");
const file = process.argv[2] || "build/crc.exe";
const exe = Uint8Array.from(readFileSync(file));
for (const input of ["", "123456789", "Steam", "DroidDeck", "A".repeat(256), "é🌐"]) {
    const result = await run(exe.buffer, input);
    assert.equal(result.exit, 0);
    assert.equal(result.calls, 5);
    if (input === "123456789") assert.equal(result.output, "CRC32 CBF43926\r\n");
    if (!input) assert.equal(result.output, "CRC32 00000000\r\n");
    if (input && process.platform === "win32")
        assert.equal(result.output, execFileSync(file, {input, windowsHide:true, encoding:"utf8"}));
}
const bad = exe.slice();
bad[0] = 0;
await assert.rejects(run(bad.buffer, ""), /x86-64/);
const headers = new DataView(exe.buffer);
const section = headers.getUint32(60,true)+24+240;
const first = headers.getUint32(section+20,true);
const changed = exe.slice();
changed[first] = 0xcc;
await assert.rejects(run(changed.buffer, ""), /Unsupported instruction/);
changed.set([0xeb,0xfe], first);
await assert.rejects(run(changed.buffer, ""), /unreachable/);
console.log("Win64 console checks passed");
