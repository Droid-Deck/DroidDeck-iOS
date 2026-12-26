import {decode,lower} from './adapter.mjs';
async function compile(wabt, text, win64, guest=null) {
  const entry = /^IR-pre (0x[0-9a-f]+):/m.exec(text);
  if (!entry) throw Error("Missing FEX entry");
  const ir = decode(text,BigInt(entry[1]));
  const wat = lower(JSON.parse(JSON.stringify(ir)),win64,guest);
  const mod = wabt.parseWat('kernel.wat',wat);
  mod.validate();
  const {buffer} = mod.toBinary({});
  mod.destroy();
  const {instance} = await WebAssembly.instantiate(buffer,guest?{pe:{memory:guest.memory}}:{});
  return {ir,buffer,instance};
}

export async function verifyWineCall(wabt,text,guest,invoke) {
  if (guest.imports.join()!=='RtlComputeCrc32,RtlFillMemory' || guest.entry!==4096) throw Error('Wrong PE fixture');
  if (guest.mapped && BigInt(/^IR-pre (0x[0-9a-f]+):/m.exec(text)?.[1] ?? 0)!==guest.base+BigInt(guest.entry))
    throw Error('Wine mapping and FEX entry disagree');
  const {instance}=await compile(wabt,text,true,guest);
  const view=new DataView(guest.memory.buffer);
  const top=view.byteLength-40;
  const stack=guest.stackBase+BigInt(top-guest.stackOffset);
  const stop=0x76543210n;
  view.setBigUint64(top,stop,true);
  const {run}=instance.exports;
  let frame=run(0n,stack,0n), value, calls=0;
  while (frame[0]!==stop) {
    const [target,sp,,rcx,rdx,r8,next,link]=frame;
    const name=guest.imports[Number(target)-1];
    if (++calls>256 || !name || sp<guest.stackBase || sp>stack-40n || (sp&15n)!==8n ||
        !next || link!==view.getBigUint64(guest.stackOffset+Number(sp-guest.stackBase),true) ||
        !guest.sections.some(([lo,hi])=>link>=guest.base+BigInt(lo) && link<guest.base+BigInt(hi)))
      throw Error('Invalid Win64 call frame');
    const fill=name==='RtlFillMemory';
    const [ptr,length,arg]=fill ? [rcx,rdx,r8&255n] : [rdx,r8&0xffffffffn,rcx&0xffffffffn];
    const onStack=ptr>=guest.stackBase && ptr<guest.stackBase+BigInt(guest.stackSize);
    const rva=ptr-(onStack?guest.stackBase:guest.base);
    if (length<=0n || length>4096n || rva<0n || (onStack ? rva+length>BigInt(guest.stackSize) :
        !guest.dataSections.some(s=>rva>=BigInt(s.start) && rva+length<=BigInt(s.end) && (!fill || s.writable))))
      throw Error('Invalid Wine buffer');
    const region=new Uint8Array(view.buffer,(onStack?guest.stackOffset:0)+Number(rva),Number(length));
    const reply=await invoke({name,onStack,rva:Number(rva),size:Number(length),argument:Number(arg),data:Array.from(region)});
    if (!Number.isInteger(reply.value) || reply.value<0 || reply.value>0xffffffff ||
        !Array.isArray(reply.data) || reply.data.length!==region.length ||
        reply.data.some(x=>!Number.isInteger(x)||x<0||x>255)) throw Error('Invalid Wine response');
    region.set(reply.data);
    value=reply.value;
    frame=run(next,sp+8n,BigInt(value));
  }
  const [pc,end,exit]=frame;
  if (!calls || pc!==stop || end!==stack+8n || exit!==0n) throw Error('Wine call or guest return failed');
  return {exit:Number(exit),crc:value,calls};
}

export async function verifyHelper(wabt,text) {
  const {ir,buffer,instance} = await compile(wabt,text,true);
  const {memory,run} = instance.exports;
  const view = new DataView(memory.buffer);
  let cases=0;
  for (const input of ['', 'steam.exe', '"C:\\Games\\Peggle.exe"', '日本語🎮', 'abc\0xyz', 'a'.repeat(1024)+'"']) {
    for (const unit of [0,34,92,97,120,0x65e5,0xd83c,0xdfae,0xffff]) {
      const base=4096;
      for (let i=0;i<=input.length;i++) view.setUint16(base+2*i,input.charCodeAt(i)||0,true);
      view.setBigUint64(8192,0x401234n,true);
      const [pc,sp,rax]=run(base,unit);
      const index=(input.split('\0')[0]+'\0').indexOf(String.fromCharCode(unit));
      if (pc!==0x401234n || sp!==8200n || rax!==BigInt(index<0?0:base+2*index))
        throw Error('Proton strchrW mismatch at case '+cases);
      cases++;
    }
  }
  return {cases,ops:ir.ops.length,bytes:buffer.length};
}

export async function verify(wabt, text, expected) {
  const {ir,buffer,instance} = await compile(wabt,text,false);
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
