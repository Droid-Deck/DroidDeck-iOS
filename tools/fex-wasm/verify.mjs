import {decode,lower} from './adapter.mjs';
export async function verify(wabt, text, expected) {
  const entry = /^IR-pre (0x[0-9a-f]+):/m.exec(text);
  if (!entry) throw Error("Missing FEX entry");
  const ir = decode(text,BigInt(entry[1]));
  const wat = lower(JSON.parse(JSON.stringify(ir)));
  const mod = wabt.parseWat('kernel.wat',wat);
  mod.validate();
  const {buffer} = mod.toBinary({});
  mod.destroy();
  const {instance} = await WebAssembly.instantiate(buffer);
  const {memory,run} = instance.exports;
  const ram = new Uint8Array(memory.buffer);
  const view = new DataView(memory.buffer);
  let index=0;
  const flags = new Set();
  for (const seed of [12345,0,0x7fffffff,0x80000000,0xffffffff]) {
    for (const count of [10000,1,2,17,65537]) {
      ram.fill(0);
      ram[0x3f9]=1;
      view.setBigUint64(8192,0x401234n,true);
      const [pc,sp] = run(seed,count);
      if (pc!==0x401234n || sp!==8200n) throw Error('Return address or stack mismatch');
      for (let j=0;j<16;j++) {
        if (ram[4096+j]!==expected[index]) throw Error('Mismatch '+[seed,count,j,ram[4096+j],expected[index]]);
        index++;
      }
      flags.add(view.getUint32(4104,true));
    }
  }
  if (index!==expected.length) throw Error('Unexpected reference size');
  return {version:ir.version,ops:ir.ops.length,bytes:buffer.length,cases:index/16,matched:index,flags:[...flags]};
}
