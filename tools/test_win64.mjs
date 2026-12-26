import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {readFileSync} from "node:fs";
import vm from "node:vm";

const runtime = vm.runInThisContext(readFileSync("app/win64.js", "utf8") + "\nrunWindows");
const decoder = process.argv[3] && await vm.runInThisContext(readFileSync("app/fex.js","utf8")+"\nfexFrontend")(readFileSync(process.argv[3]));
let decoded = 0;
const run = (exe,input)=>runtime(exe,input,decoder && ((...args)=>{
    decoded++;
    return decoder(...args);
}));
const file = process.argv[2] || "build/crc.exe";
const exe = Uint8Array.from(readFileSync(file));
for (const input of ["", "123456789", "Steam", "DroidDeck", "A".repeat(256), "é🌐"]) {
    decoded = 0;
    const result = await run(exe.buffer, input);
    if (decoder) assert.equal(decoded,result.instructions);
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
if (decoder) {
    await assert.rejects(runtime(exe.buffer,"",()=>{throw Error("decoder stopped")}),/decoder stopped/);
    assert.throws(()=>decoder(Uint8Array.of(0x48,0xb8),0n,null,null,()=>{throw Error("truncated")}),/truncated/);
}
changed[first] = 0xcc;
await assert.rejects(run(changed.buffer, ""), /Unsupported instruction/);
changed.set([0xeb,0xfe], first);
await assert.rejects(run(changed.buffer, ""), /unreachable/);
if (process.argv[4]) {
    assert.ok(decoder, "Pass the FEX decoder before reverse.exe");
    const reverse = Uint8Array.from(readFileSync(process.argv[4]));
    for (const input of ["", "123456789fex", "DroidDeck", "abcd".repeat(64)]) {
        decoded=0;
        const result=await run(reverse.buffer,input);
        assert.equal(result.exit,0);
        assert.equal(result.calls,5);
        assert.equal(decoded,result.instructions);
        assert.equal(result.output,[...input].reverse().join(""));
        if (input && process.platform==="win32")
            assert.equal(result.output,execFileSync(process.argv[4],{input,windowsHide:true,encoding:"utf8"}));
    }
}
console.log("Win64 console checks passed");
