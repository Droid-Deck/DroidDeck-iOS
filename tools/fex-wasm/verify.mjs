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

export function wineHeap(guest) {
  const blocks=[];
  const table=new DataView(guest.memory.buffer,guest.heapTable,65536);
  function publish() {
    for (const [i,b] of blocks.entries()) {
      table.setBigUint64(i*16,b.base,true);
      table.setUint32(i*16+8,b.size,true);
      table.setUint32(i*16+12,b.offset,true);
    }
    table.setBigUint64(blocks.length*16,0n,true);
  }
  function add(base,size) {
    const end=base+BigInt(size);
    const overlaps=(start,n)=>base<start+BigInt(n) && end>start;
    if (base<=0n || end>1n<<63n || !Number.isSafeInteger(size) || size<=0 || blocks.length>=128 ||
        overlaps(guest.base,guest.image.length) || overlaps(guest.stackBase,guest.stackSize) ||
        blocks.some(b=>overlaps(b.base,b.size))) throw Error('Invalid Wine heap range');
    let offset=guest.heapOffset;
    for (const b of blocks) {
      if (offset+size<=b.offset) break;
      offset=Math.ceil((b.offset+b.size)/16)*16;
    }
    if (offset+size>guest.heapTable) throw Error('Wine heap mirror full');
    new Uint8Array(guest.memory.buffer,offset,size).fill(0);
    blocks.push({base,size,offset});
    blocks.sort((a,b)=>a.offset-b.offset);
    publish();
  }
  function remove(base) {
    const index=blocks.findIndex(b=>b.base===base);
    if (index<0) throw Error('Unknown Wine allocation');
    blocks.splice(index,1);
    publish();
  }
  publish();
  return {add,remove,blocks};
}

export function attachTeb(guest,fs,teb) {
  const end=fs+BigInt(teb.length);
  if (guest.bits!==32 || teb.length!==(guest.loader?0x1800:4096) || fs<65536n || end>1n<<32n ||
      (fs<guest.base+BigInt(guest.image.length) && end>guest.base) ||
      (fs<guest.stackBase+BigInt(guest.stackSize) && end>guest.stackBase))
    throw Error('Invalid TEB32 range');
  const offset=guest.heapTable-65536;
  const view=new DataView(guest.memory.buffer,offset,4096);
  new Uint8Array(guest.memory.buffer,offset,teb.length).set(teb);
  if (BigInt(view.getUint32(24,true))!==fs ||
      BigInt(view.getUint32(4,true))!==guest.stackBase+BigInt(guest.stackSize))
    throw Error('Inconsistent Wine TEB32');
  guest.fs=fs;
  guest.tebOffset=offset;
  guest.tebSize=teb.length;
}

export async function runX86(wabt,guest,lift,invoke) {
  const memory=new DataView(guest.memory.buffer);
  const cache=new Map(), calls=[];
  const top=guest.stackBase+BigInt(guest.stackSize)-16n;
  const registers=Array(8).fill(0n);
  registers[4]=top;
  if (guest.loader) {
    const {sp,eax,ebx,frame,peb}=guest.loader;
    if (BigInt(sp)<guest.stackBase || BigInt(sp+frame.length)!==top || frame.length<20 ||
        new DataView(frame.buffer,frame.byteOffset,frame.length).getUint32(4,true)!==sp+20)
      throw Error('Invalid Wine loader frame');
    const base=BigInt(ebx), end=base+BigInt(peb.length);
    if (![4096,8192].includes(peb.length) || ebx!==memory.getUint32(guest.tebOffset+48,true) || base<65536n || end>1n<<32n ||
        (base<guest.fs+BigInt(guest.tebSize) && end>guest.fs) || (base<guest.base+BigInt(guest.image.length) && end>guest.base) ||
        (base<guest.stackBase+BigInt(guest.stackSize) && end>guest.stackBase))
      throw Error('Invalid PEB32 range');
    const offset=guest.tebOffset+guest.tebSize;
    new Uint8Array(guest.memory.buffer,offset,peb.length).set(peb);
    memory.setBigUint64(guest.heapTable,base,true);
    memory.setUint32(guest.heapTable+8,peb.length,true);
    memory.setUint32(guest.heapTable+12,offset,true);
    const params=guest.loader.params;
    if (params?.length) {
      const start=BigInt(memory.getUint32(offset+16,true)), limit=start+BigInt(params.length);
      const dest=offset+peb.length;
      if (dest+params.length>guest.heapTable || start<65536n || limit>1n<<32n ||
          (start<end && limit>base) || (start<guest.fs+BigInt(guest.tebSize) && limit>guest.fs) ||
          (start<guest.base+BigInt(guest.image.length) && limit>guest.base) ||
          (start<guest.stackBase+BigInt(guest.stackSize) && limit>guest.stackBase))
        throw Error('Invalid process parameters');
      new Uint8Array(guest.memory.buffer,dest,params.length).set(params);
      memory.setBigUint64(guest.heapTable+16,start,true);
      memory.setUint32(guest.heapTable+24,params.length,true);
      memory.setUint32(guest.heapTable+28,dest,true);
    }
    new Uint8Array(guest.memory.buffer,guest.stackOffset+Number(BigInt(sp)-guest.stackBase),frame.length).set(frame);
    registers[0]=BigInt(eax);
    registers[3]=BigInt(ebx);
    registers[4]=BigInt(sp);
  }
  let pc=guest.base+BigInt(guest.entry), blocks=0, returns=0;
  const state=()=>({pc:Number(pc),blocks,returns,calls,translated:cache.size});
  while (blocks<256) {
    const entry=Number(pc-guest.base);
    const section=guest.sections.find(([lo,hi])=>entry>=lo && entry<hi);
    if (!section) throw Error('Invalid x86 code address');
    let run=cache.get(pc);
    if (!run) {
      const dump=await lift(Number(pc),section);
      if (BigInt(/^IR-pre (0x[0-9a-f]+):/m.exec(dump)?.[1] ?? 0)!==pc) throw Error('Wrong x86 PC');
      try {
        run=(await compile(wabt,dump,true,{...guest,entry})).instance.exports;
      } catch (error) {
        return {...state(),reason:String(error).slice(0,120)};
      }
      cache.set(pc,run);
    }
    let outputRegs;
    try { outputRegs=run.run(...registers); }
    catch (error) {
      return {...state(),reason:'Last VA 0x'+run.lastVA.value.toString(16)+' '+String(error).slice(0,96)};
    }
    const [target,kind,...regs]=outputRegs;
    registers.splice(0,8,...regs);
    blocks++;
    pc=target;
    const sp=registers[4];
    if (sp<guest.stackBase || sp>top) throw Error('Invalid x86 stack');
    if (kind===2n) returns++;
    if (kind!==1n || !target || target>BigInt(guest.imports.length)) continue;
    const name=guest.imports[Number(target)-1];
    const output=['kernel32.dll!GetSystemTimeAsFileTime','kernel32.dll!QueryPerformanceCounter'].includes(name);
    if (!output && !['kernel32.dll!GetCurrentProcessId','kernel32.dll!GetCurrentThreadId','kernel32.dll!GetTickCount'].includes(name))
      return {...state(),pc:Number(guest.base)+entry,reason:name};
    const pop=output?8n:4n;
    if (sp+pop>top) throw Error('Invalid stdcall frame');
    const slot=guest.stackOffset+Number(sp-guest.stackBase);
    pc=BigInt(memory.getUint32(slot,true));
    const ptr=output?BigInt(memory.getUint32(slot+4,true)):0n;
    if (output && (ptr<sp+pop || ptr+8n>top)) throw Error('Invalid x86 output buffer');
    const result=await invoke(name);
    if (output) memory.setBigUint64(guest.stackOffset+Number(ptr-guest.stackBase),BigInt(result.output),true);
    registers[0]=BigInt.asUintN(32,BigInt(result.value));
    registers[4]+=pop;
    calls.push(name);
  }
  return {...state(),reason:'Block limit'};
}

export async function verifyWineCall(wabt,text,guest,invoke,lift) {
  if (!guest.sections.some(([start,end])=>guest.entry>=start && guest.entry<end))
    throw Error('Entry outside executable section');
  if (guest.mapped && BigInt(/^IR-pre (0x[0-9a-f]+):/m.exec(text)?.[1] ?? 0)!==guest.base+BigInt(guest.entry))
    throw Error('Wine mapping and FEX entry disagree');
  const {instance}=await compile(wabt,text,true,guest);
  const view=new DataView(guest.memory.buffer);
  const top=view.byteLength-40;
  const stack=guest.stackBase+BigInt(top-guest.stackOffset);
  const stop=0x76543210n;
  view.setBigUint64(top,stop,true);
  const functions=new Map([[guest.base+BigInt(guest.entry),instance.exports]]);
  const callers=[];
  const saved=['r3','r5','r6','r7','r12','r13','r14','r15'];
  let current=instance.exports;
  const run=(next,sp,rax)=>current.run(next,sp,rax,0n,0n,0n,0n);
  const executable=pc=>guest.sections.some(([lo,hi])=>pc>=guest.base+BigInt(lo) && pc<guest.base+BigInt(hi));
  const heap=wineHeap(guest);
  let handle=0n, frame=run(0n,stack,0n), value, calls=0, guestCalls=0;
  while (true) {
    const [target,sp,rax,rcx,rdx,r8,next,link,r9]=frame;
    if (!next) {
      if (!callers.length) break;
      const caller=callers.pop();
      if (target!==caller.link || sp!==caller.sp+8n) throw Error('Invalid guest return frame');
      current=caller.fn;
      saved.forEach((key,i)=>current[key].value=caller.regs[i]);
      frame=run(caller.next,sp,rax);
      continue;
    }
    const name=guest.imports[Number(target)-1];
    const ceiling=callers.length ? callers[callers.length-1].sp : stack;
    if (calls+guestCalls>=256 || sp<guest.stackBase || sp>ceiling-40n || (sp&15n)!==8n ||
        link!==view.getBigUint64(guest.stackOffset+Number(sp-guest.stackBase),true) || !executable(link))
      throw Error('Invalid Win64 call frame');
    if (!name) {
      if (!lift || !guest.mapped || !executable(target)) throw Error('Invalid guest call target');
      let fn=functions.get(target);
      if (!fn) {
        const entry=Number(target-guest.base);
        const dump=await lift(entry);
        if (BigInt(/^IR-pre (0x[0-9a-f]+):/m.exec(dump)?.[1] ?? 0)!==target)
          throw Error('FEX callee address mismatch');
        fn=(await compile(wabt,dump,true,{...guest,entry})).instance.exports;
        functions.set(target,fn);
      }
      const regs=saved.map(key=>current[key].value);
      callers.push({fn:current,next,link,sp,regs});
      current=fn;
      saved.forEach((key,i)=>current[key].value=regs[i]);
      guestCalls++;
      frame=current.run(0n,sp,rax,rcx,rdx,r8,r9);
      continue;
    }
    calls++;
    if (name!=='RtlComputeCrc32' && name!=='RtlFillMemory') {
      const start=guest.stackOffset+Number(sp-guest.stackBase);
      const create=name==='RtlCreateHeap', allocate=name==='RtlAllocateHeap', free=name==='RtlFreeHeap';
      if (create) {
        if (handle || rcx!==2n || rdx || r8 || r9 || sp>ceiling-56n ||
            view.getBigUint64(start+40,true) || view.getBigUint64(start+48,true)) throw Error('Invalid heap creation');
      } else if (!handle || rcx!==handle || (allocate && (rdx!==8n || r8<=0n || r8>0x1000000n)) ||
                 (free && (rdx || !heap.blocks.some(b=>b.base===r8))) ||
                 (!allocate && !free && (name!=='RtlDestroyHeap' || heap.blocks.length))) {
        throw Error('Invalid Wine heap call');
      }
      const reply=await invoke({name,handle:String(handle),pointer:String(free?r8:0n),size:allocate?Number(r8):0});
      const result=BigInt(reply.value);
      if (create) {
        if (result<=0n || result>=1n<<63n) throw Error('Wine heap unavailable');
        handle=result;
      } else if (allocate) heap.add(result,Number(r8));
      else if (free) {
        if (result!==1n) throw Error('Wine free failed');
        heap.remove(r8);
      } else {
        if (result) throw Error('Wine destroy failed');
        handle=0n;
      }
      frame=run(next,sp+8n,result);
      continue;
    }
    const fill=name==='RtlFillMemory';
    const [ptr,length,arg]=fill ? [rcx,rdx,r8&255n] : [rdx,r8&0xffffffffn,rcx&0xffffffffn];
    const onStack=ptr>=guest.stackBase && ptr<guest.stackBase+BigInt(guest.stackSize);
    const block=heap.blocks.find(b=>ptr>=b.base && ptr<b.base+BigInt(b.size));
    const rva=ptr-(block?block.base:onStack?guest.stackBase:guest.base);
    if (length<=0n || length>4096n || rva<0n || (block ? rva+length>BigInt(block.size) : onStack ? rva+length>BigInt(guest.stackSize) :
        !guest.dataSections.some(s=>rva>=BigInt(s.start) && rva+length<=BigInt(s.end) && (!fill || s.writable))))
      throw Error('Invalid Wine buffer');
    const region=new Uint8Array(view.buffer,(block?block.offset:onStack?guest.stackOffset:0)+Number(rva),Number(length));
    const reply=await invoke({name,onStack,allocation:String(block?.base??0n),rva:Number(rva),size:Number(length),argument:Number(arg),data:Array.from(region)});
    if (!Number.isInteger(reply.value) || reply.value<0 || reply.value>0xffffffff ||
        !Array.isArray(reply.data) || reply.data.length!==region.length ||
        reply.data.some(x=>!Number.isInteger(x)||x<0||x>255)) throw Error('Invalid Wine response');
    region.set(reply.data);
    value=reply.value;
    frame=run(next,sp+8n,BigInt(value));
  }
  const [pc,end,exit]=frame;
  if (!calls || handle || pc!==stop || end!==stack+8n || exit!==0n) throw Error('Wine call or guest return failed');
  return {exit:Number(exit),crc:value,calls,guestCalls,functions:functions.size};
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
