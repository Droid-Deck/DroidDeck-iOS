import {readFileSync,writeFileSync,mkdirSync,copyFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
import {execFileSync} from 'node:child_process';
import {resolve} from 'node:path';
import wabt from 'wabt';
import {decode,lower} from './adapter.mjs';
import {verify,verifyHelper,verifyWineCall,wineHeap,runX86,attachTeb} from './verify.mjs';
import vm from 'node:vm';

const live = process.argv.includes('--lift') ? resolve(process.argv[process.argv.indexOf('--lift')+1]) : null;
process.chdir(fileURLToPath(new URL('.',import.meta.url)));
const read = name=>readFileSync(name,'utf8');
const dumps = live && execFileSync(resolve(live,'lift'),{encoding:'utf8'}).trim().split(/(?=^IR-pre 0x)/m).map(text=>text.trim());
if (live) {
  assert.equal(dumps.length,4);
  assert.deepEqual(dumps.slice(0,2),dumps.slice(2));
}
const fixtures = ['kernel','variant'].map((name,i)=>[
  live ? dumps[i] : read(name+'.ir'),
  JSON.parse(read(name+'.json'))
]);
const [[text,expected],[other]] = fixtures;
const compiler = await wabt();
async function testX86(game) {
  const teb=new Uint8Array(game.loader?0x1800:4096), tib=new DataView(teb.buffer);
  const fs=0x7ff00000n;
  tib.setUint32(0,0xffffffff,true);
  tib.setUint32(4,Number(game.stackBase)+game.stackSize,true);
  tib.setUint32(24,Number(fs),true);
  if (game.loader) tib.setUint32(48,game.loader.ebx,true);
  assert.throws(()=>attachTeb(game,game.stackBase,teb),/Invalid TEB32/);
  assert.throws(()=>attachTeb(game,fs+4096n,teb),/Inconsistent Wine TEB32/);
  attachTeb(game,fs,teb);
  return runX86(compiler,game,(pc,[lo,hi])=>execFileSync(resolve(live,'lift'),
    ['x86',String(Number(game.base)+lo),String(pc)],{input:game.image.subarray(lo,hi),encoding:'utf8'}),
    async()=>({value:123,output:'123456789012345'}));
}
if (live) {
  const memory=new WebAssembly.Memory({initial:4});
  const image=new Uint8Array(memory.buffer,0,0x3000);
  // push fs:[0], pop eax, mov [0x402000],eax, call [0x402004]
  image.set([0x64,0xff,0x35,0,0,0,0,0x58,0xa3,0,0x20,0x40,0,0xff,0x15,4,0x20,0x40,0],0x1000);
  image[0x2004]=1;
  const result=await testX86({memory,image,base:0x400000n,entry:4096,bits:32,stackBase:0x70000000n,
    stackSize:65536,stackOffset:196608,heapTable:131072,sections:[[4096,4115]],
    dataSections:[{start:8192,end:12288,writable:true}],imports:['test!stop']});
  assert.equal(result.reason,'test!stop');
  assert.equal(new DataView(memory.buffer).getUint32(8192,true),0xffffffff);
  for (const [opcode,taken] of [[0x77,[false,false,true]],[0x73,[false,true,true]],
                                [0x72,[true,false,false]],[0x76,[true,true,false]],
                                [0x7f,[false,false,false,true,false]],[0x7d,[false,true,false,true,false]],
                                [0x7c,[true,false,true,false,true]],[0x7e,[true,true,true,false,true]]]) {
    for (const [index,value] of [0,1,0xffffffff,2,0x80000000].slice(0,taken.length).entries()) {
      image.set([0xb8,0,0,0,0,0x83,0xf8,1,opcode,6,
                 0xff,0x15,4,0x20,0x40,0,0xff,0x15,8,0x20,0x40,0],0x1000);
      new DataView(memory.buffer).setUint32(0x1001,value,true);
      image[0x2008]=2;
      const branch=await testX86({memory,image,base:0x400000n,entry:4096,bits:32,stackBase:0x70000000n,
        stackSize:65536,stackOffset:196608,heapTable:131072,sections:[[4096,4118]],
        dataSections:[{start:8192,end:12288,writable:true}],imports:['fallthrough','taken']});
      assert.equal(branch.reason,taken[index]?'taken':'fallthrough');
    }
  }
}
if (live && process.argv.includes('--loader32')) {
  const load=vm.runInThisContext(read('../../app/win64.js')+'\nloadWindowsImage');
  const i=process.argv.indexOf('--loader32');
  const file=Uint8Array.from(readFileSync(process.argv[i+1])).buffer;
  const game=load(file,null,[],BigInt(process.argv[i+2]),0xe20000n,32);
  game.entry=Number(process.argv[i+3]);
  const frame=new Uint8Array(716+20), sp=Number(game.stackBase)+game.stackSize-16-frame.length;
  game.loader={sp,eax:0x401000,ebx:0x311000,frame,peb:new Uint8Array(8192)};
  await assert.rejects(testX86(game),/Invalid Wine loader frame/);
  new DataView(frame.buffer).setUint32(4,sp+20,true);
  game.loader.params=new Uint8Array(64);
  await assert.rejects(testX86(game),/Invalid process parameters/);
  game.loader.params=undefined;
  const result=await testX86(game);
  console.log('Wine i386 loader with mock context',result);
  assert.ok(result.blocks>=202 && result.returns>=10);
}
if (live && process.argv.includes('--pe32')) {
  const load=vm.runInThisContext(read('../../app/win64.js')+'\nloadWindowsImage');
  const file=Uint8Array.from(readFileSync(process.argv[process.argv.indexOf('--pe32')+1])).buffer;
  console.log('PE32 host with mock TEB and imports',await testX86(load(file,null,[],null,null,32)));
}
if (live && process.argv.includes('--proton')) {
  const helper = execFileSync(resolve(live,'lift'),['helper'],{encoding:'utf8'});
  console.log('Proton',await verifyHelper(compiler,helper));
  await assert.rejects(verifyHelper(compiler,helper.replace('EQ,','INVALID,')),/Unsupported/);
  const call=execFileSync(resolve(live,'lift'),['call'],{encoding:'utf8'});
  const load=vm.runInThisContext(read('../../app/win64.js')+'\nloadWindowsImage');
  const file=Uint8Array.from(readFileSync(resolve(live,'wine-call.exe'))).buffer;
  const symbols=['RtlComputeCrc32','RtlFillMemory'];
  const guest=load(file,'ntdll.dll',symbols);
  const service=async ({name,argument,data,rva,size,onStack})=>{
    const offset=onStack ? 65536-80 : 0x3000;
    assert.equal(data.length,size);
    if (name==='RtlFillMemory') {
      assert.deepEqual([argument,rva,size],[57,offset+8,1]);
      data[0]=argument;
      return {value:0,data};
    }
    assert.deepEqual([name,argument,rva,size],['RtlComputeCrc32',0,offset,9]);
    assert.equal(Buffer.from(data.slice(0,9)).toString(),'123456789');
    return {value:0xcbf43926,data};
  };
  const expected=await verifyWineCall(compiler,call,guest,service);
  assert.equal(expected.exit,0);
  assert.equal(expected.calls,4);
  const liftSection=(input,...offsets)=>execFileSync(resolve(live,'lift'),['section',...offsets.map(String)],{input,encoding:'utf8'});
  const tiny=Uint8Array.of(0xcc,0x48,0x31,0xc0,0xc3);
  assert.match(liftSection(tiny,1),/ExitFunction/);
  assert.throws(()=>liftSection(tiny,tiny.length),{status:1});
  assert.throws(()=>liftSection(tiny.subarray(0,3),1),{status:1});
  const mapped=liftSection(new Uint8Array(file,1024,512),0);
  const base=BigInt(/^IR-pre (0x[0-9a-f]+):/m.exec(mapped)[1])-4096n;
  const image=new Uint8Array(guest.image.length);
  image.set(new Uint8Array(file,0,1024));
  for (const [i,rva] of [4096,8192,16384].entries()) image.set(new Uint8Array(file,1024+512*i,512),rva);
  const fromWine=(bytes,at=base)=>load(bytes,'ntdll.dll',symbols,at,0x7100000000n);
  const child=fromWine(image.buffer);
  await assert.rejects(verifyWineCall(compiler,mapped,{...child,entry:0x3000},service),/outside executable section/);
  assert.deepEqual(await verifyWineCall(compiler,mapped,child,service),expected);
  assert.throws(()=>fromWine(image.buffer.slice(0,-1)),/Invalid Wine image/);
  await assert.rejects(verifyWineCall(compiler,mapped,fromWine(image.buffer,base+4096n)),/entry disagree/);
  const module=compiler.parseWat('mapped.wat',lower(decode(mapped,base+4096n),true,child));
  const {instance}=await WebAssembly.instantiate(module.toBinary({}).buffer,{pe:{memory:child.memory}});
  module.destroy();
  for (const offset of [-0x100000000n,0x100000000n])
    assert.throws(()=>instance.exports.run(0n,base+offset+65536n,0n,0n,0n,0n,0n),WebAssembly.RuntimeError);
  for (const offset of [-8n,0n,65552n])
    assert.throws(()=>instance.exports.run(0n,child.stackBase+offset,0n,0n,0n,0n,0n),WebAssembly.RuntimeError);
  assert.throws(()=>load(image.buffer,'ntdll.dll',symbols,base,base+4096n),/Invalid guest stack/);
  const readOnly=fromWine(image.buffer);
  for (const section of readOnly.dataSections) section.writable=false;
  await assert.rejects(verifyWineCall(compiler,mapped,readOnly,service),WebAssembly.RuntimeError);
  for (const corrupt of ['value','data']) for (const onStack of [true,false]) {
    await assert.rejects(verifyWineCall(compiler,mapped,fromWine(image.buffer),async request=>{
      const result=await service(request);
      if (request.name==='RtlComputeCrc32' && request.onStack===onStack) {
        if (corrupt==='value') result.value=0;
        else result.data[8]=0;
      }
      return result;
    }),/guest return failed/);
  }
  await assert.rejects(verifyWineCall(compiler,mapped,fromWine(image.buffer),async()=>({value:0,data:[]})),/Invalid Wine response/);
  const heapFile=readFileSync(resolve(live,'wine-heap.exe'));
  const heapEntry=heapFile.readUInt32LE(heapFile.readUInt32LE(60)+40);
  assert.equal(heapEntry,0x1010);
  const [heapIR,calleeIR]=liftSection(heapFile.subarray(1024,1536),heapEntry-4096,0x190).split(/(?=^IR-pre 0x)/m);
  const heapBase=BigInt(/^IR-pre (0x[0-9a-f]+):/m.exec(heapIR)[1])-BigInt(heapEntry);
  const raw=new Uint8Array(20480);
  raw.set(heapFile.subarray(0,1024));
  for (const [i,rva] of [4096,8192,16384].entries()) raw.set(heapFile.subarray(1024+512*i,1536+512*i),rva);
  const heapGuest=()=>load(raw.buffer,'ntdll.dll',[...symbols,'RtlCreateHeap','RtlAllocateHeap','RtlFreeHeap','RtlDestroyHeap'],heapBase,0x7100000000n);
  const first=0x7200000100n, second=0x7300000100n;
  const allocations=new Set();
  const heapService=async request=>{
    const {name,size,pointer,allocation,data,rva,argument,onStack}=request;
    if (name==='RtlCreateHeap') return {value:'12345'};
    if (name==='RtlAllocateHeap') {
      assert.equal(request.handle,'12345');
      const base=size===128?first:second;
      allocations.add(String(base));
      return {value:String(base)};
    }
    if (name==='RtlFreeHeap') {
      assert(allocations.delete(pointer));
      return {value:'1'};
    }
    if (name==='RtlDestroyHeap') {
      assert.equal(allocations.size,0);
      return {value:'0'};
    }
    if (allocation==='0' && !onStack) return service(request);
    if (name==='RtlFillMemory') {
      assert.deepEqual([allocation,rva,size,argument],[onStack?'0':String(first),onStack?65432:24,1,57]);
      return {value:0,data:[57]};
    }
    assert.deepEqual([allocation,rva,size,Buffer.from(data).toString()],
      [onStack?'0':String(second),onStack?65424:4088,9,'123456789']);
    return {value:0xcbf43926,data};
  };
  let lifts=0;
  const liftGuest=async entry=>{
    assert.equal(entry,0x1190);
    lifts++;
    return calleeIR;
  };
  await assert.rejects(verifyWineCall(compiler,heapIR,heapGuest(),heapService),/Invalid guest call target/);
  await assert.rejects(verifyWineCall(compiler,heapIR,heapGuest(),heapService,async()=>heapIR),/callee address mismatch/);
  const damaged=heapGuest();
  await assert.rejects(verifyWineCall(compiler,heapIR,damaged,async request=>{
    if (request.name==='RtlComputeCrc32') {
      const stack=new BigUint64Array(damaged.memory.buffer,damaged.stackOffset);
      const slot=stack.indexOf(heapBase+0x1055n);
      assert(slot>=0);
      stack[slot]+=1n;
    }
    return heapService(request);
  },async()=>calleeIR),/Invalid guest return frame/);
  assert.deepEqual(await verifyWineCall(compiler,heapIR,heapGuest(),heapService,liftGuest),
    {calls:12,guestCalls:3,functions:2,crc:0xcbf43926,exit:0});
  assert.equal(lifts,1);
  const liveGuest=heapGuest();
  const heapWat=lower(decode(heapIR,heapBase+BigInt(heapEntry)),true,liveGuest)
    .replace('(func $heap ', '(func $heap (export "resolveHeap") ');
  const heapModule=compiler.parseWat('heap.wat',heapWat);
  const {instance:heapInstance}=await WebAssembly.instantiate(heapModule.toBinary({}).buffer,{pe:{memory:liveGuest.memory}});
  heapModule.destroy();
  const {resolveHeap}=heapInstance.exports;
  const mirror=wineHeap(liveGuest);
  mirror.add(first,128);
  assert.equal(resolveHeap(first+127n,1n),resolveHeap(first,128n)+127);
  assert.throws(()=>resolveHeap(first+127n,2n),WebAssembly.RuntimeError);
  assert.throws(()=>resolveHeap(first+0x100000000n,1n),WebAssembly.RuntimeError);
  assert.throws(()=>mirror.add(first+64n,128),/Invalid Wine heap range/);
  mirror.remove(first);
  assert.throws(()=>resolveHeap(first,1n),WebAssembly.RuntimeError);
  assert.throws(()=>mirror.remove(first),/Unknown Wine allocation/);
  console.log('Win64 image, stack and heap ABI passed');
}
for (const pair of fixtures) console.log(await verify(compiler,...pair));
await assert.rejects(verify(compiler,other,expected),/Mismatch/);
const address=BigInt(/^IR-pre (0x[0-9a-f]+):/m.exec(text)[1]);
assert.throws(()=>lower(decode(text.replace('Lshl','UnknownOp'),address)),/Unsupported/);
assert.throws(()=>lower(decode(text.replace('NEQ','EQ'),address)),/Unsupported/);
assert.throws(()=>lower({version:2}),/version/);
if (process.argv.includes('--web')) {
  mkdirSync('web',{recursive:true});
  copyFileSync('node_modules/wabt/index.js','web/wabt.js');
  copyFileSync('adapter.mjs','web/adapter.js');
  writeFileSync('web/verify.js',read('verify.mjs').replace('./adapter.mjs','./adapter.js'));
  writeFileSync('web/index.html','<!doctype html><meta charset=utf-8><pre id="out"></pre><script src="wabt.js"></script><script type="module">\n'+
    'const run = async () => { const {verify}=await import("./verify.js"); const w=await WabtModule(); return Promise.all('+
    JSON.stringify(fixtures).replaceAll('<','\\u003c')+'.map(pair=>verify(w,...pair))); };\n'+
    'run().then(result=>JSON.stringify(result),error=>"FAIL "+error).then(async msg=>{document.getElementById("out").textContent=msg;'+
    'if(window.webkit?.messageHandlers?.done){await fetch("/log?"+encodeURIComponent(msg));webkit.messageHandlers.done.postMessage(msg);}});</script>');
}
