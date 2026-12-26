// PE32+ console subset. Guest addresses stay in a private WASM linear memory.
function loadWindowsImage(file, dll, symbols, mappedBase = null, stackBase = null, bits = 64) {
    const x86 = bits===32;
    const fail = message => { throw new Error(message); };
    if(file.byteLength < 64 || file.byteLength > 16*1024*1024) fail("Unsupported file size");
    const pe = new DataView(file);
    const word = at => pe.getUint16(at, true);
    const long = at => pe.getUint32(at, true);
    const header = long(60), opt = header + 24;
    if (word(0) !== 0x5a4d || long(header) !== 0x4550 || word(header+4) !== (x86?0x14c:0x8664) ||
        word(opt) !== (x86?0x10b:0x20b) || !(word(opt+68)===3 || (x86 && word(opt+68)===2)))
        fail(x86?"Expected an x86 Windows executable.":"Choose an x86-64 Windows console executable.");
    const size = long(opt+56), entry = long(opt+16), base = mappedBase ?? (x86?BigInt(long(opt+28)):pe.getBigUint64(opt+24,true));
    if (x86 && (base<65536n || base+BigInt(size)>1n<<32n)) fail("Invalid x86 base");
    const mapped = mappedBase !== null;
    if (mapped && (file.byteLength !== size || base <= 0n || (base & 4095n) || base + BigInt(size) > 1n<<63n))
        fail("Invalid Wine image mapping");
    if (!size || size > 16*1024*1024 || word(header+6)>96) fail("Unsupported image size");
    if(u32Header(9) || u32Header(13) || u32Header(14)) fail("TLS, delay imports and .NET are unsupported.");
    function u32Header(index) { return long(opt+(x86?96:112)+index*8); }
    const heapPages = symbols.includes("RtlAllocateHeap") ? 256 : 0;
    const pages = Math.ceil(size/65536)+2+heapPages+Number(x86);
    const memory = new WebAssembly.Memory({initial:pages, maximum:pages});
    const image = new Uint8Array(memory.buffer,0,size), view = new DataView(memory.buffer,0,size);
    const u32 = at => view.getUint32(at,true);
    const stackSize = 65536, stackOffset = memory.buffer.byteLength - stackSize;
    stackBase ??= base + BigInt(stackOffset);
    const stackEnd = stackBase + BigInt(stackSize);
    if (stackBase <= 0n || (stackBase & 15n) || stackEnd > (1n << (x86?32n:63n)) ||
        (stackBase < base + BigInt(size) && stackEnd > base)) fail("Invalid guest stack");
    const sections = [], dataSections = [];
    if (mapped) image.set(new Uint8Array(file));
    for(let i=0; i<word(header+6); i++) {
        const s = opt + word(header+20) + i*40;
        const start = long(s+12), bytes = long(s+16);
        const end = start + long(s+8), flags = long(s+36);
        if (start + bytes > size || end > size) fail("Invalid section range");
        if (!mapped) image.set(new Uint8Array(file,long(s+20),bytes),start);
        if (flags&0x20000000) {
            if (x86 && (flags&0x80000000)) fail("Writable code unsupported");
            sections.push([start,start+bytes]);
        }
        else if (flags&0x40000000) dataSections.push({start,end,writable:!!(flags&0x80000000)});
    }
    const string = at => {
        const end = image.indexOf(0,at);
        if(end<at || end-at>128) fail("Invalid import name");
        return new TextDecoder().decode(image.subarray(at,end));
    };
    const imports = [];
    for(let d=u32Header(1), n=0; d && u32(d+12); d+=20) {
        if(++n>64) fail("Too many import tables");
        const library=string(u32(d+12)).toLowerCase();
        if(!x86 && library!==dll) fail("Unsupported import library");
        let from = u32(d) || u32(d+16), to = u32(d+16);
        const stride=x86?4:8;
        for(;u32(from); from+=stride,to+=stride) {
            if (x86) {
                if (imports.length>=4096 || !dataSections.some(s=>to>=s.start && to+4<=s.end)) fail("Invalid x86 import slot");
                const key=u32(from);
                const name=key&0x80000000 ? '#'+(key&65535) : string(key+2);
                view.setUint32(to,imports.push(library+'!'+name),true);
                continue;
            }
            const name = string(u32(from)+2);
            if(imports.length>=64 || !symbols.includes(name))
                fail("Unsupported import: "+name);
            view.setBigUint64(to,BigInt(imports.push(name)),true);
        }
    }
    const heapTable=stackOffset-65536, heapOffset=heapTable-heapPages*65536;
    return {bits,image,view,u32,imports,base,entry,sections,memory,pages,mapped,dataSections,stackBase,stackSize,stackOffset,
            heapTable,heapOffset};
}

async function runWindows(file, input, frontend) {
    const fail = message => { throw new Error(message); };
    const {image,view,u32,imports,base,entry,sections,memory,pages} =
        loadWindowsImage(file, "kernel32.dll", ["GetStdHandle","WriteFile","ReadFile","ExitProcess"]);
    let output = "", consumed = 0, calls = 0;
    const stdin = new TextEncoder().encode(input);
    const exit = {};
    function api(id, handle, ptr, count, done) {
        const name = imports[Number(id)-1];
        if(++calls>512) fail("Call limit exceeded");
        if(name==="ExitProcess") { exit.code = Number(handle & 0xffffffffn); throw exit; }
        if(name==="GetStdHandle") return handle;
        const read = name==="ReadFile";
        if(!read && name!=="WriteFile") fail("Unsupported call target");
        if(handle!==BigInt(read?0xfffffff6:0xfffffff5)) return 0n;
        const len = read ? Math.min(Number(count),stdin.length-consumed) : Number(count);
        if(len>65536 || output.length+len>65536) fail("Console limit exceeded");
        const bytes = new Uint8Array(memory.buffer,Number(ptr-base),len);
        if(read) { bytes.set(stdin.subarray(consumed,consumed+len)); consumed+=len; }
        else output += new TextDecoder().decode(bytes);
        new DataView(memory.buffer).setUint32(Number(done-base),len,true);
        return 1n;
    }

    function leb(x) {
        const a=[];
        do { const n=x&127; x>>>=7; a.push(x?n|128:n); } while(x);
        return a;
    }
    function constant(value) {
        const bytes=[0x42];
        let x=BigInt.asIntN(64,BigInt(value));
        for(;;) {
            const b=Number(x&127n);
            x>>=7n;
            if(x===(b&64?-1n:0n)) return [...bytes,b];
            bytes.push(b|128);
        }
    }
    const reg = n => [0x20,n], set = n => [0x21,n];
    const pc=16, zero=17, carry=18, fuel=19;
    const mask = bits => bits===64 ? [] : [...constant((1n<<BigInt(bits))-1n),0x83];
    const addr = value => [...value,...constant(base),0x7d,0xa7];
    const get = (op,bits) => op.r!==undefined ? [...reg(op.r),...mask(bits)] :
        [...addr(op.mem),bits===8?0x31:bits===32?0x35:0x29,0,0];
    function put(op,bits,value) {
        if(op.r===undefined) return [...addr(op.mem),...value,bits===8?0x3c:bits===32?0x3e:0x37,0,0];
        const keep = bits===8 ? [...reg(op.r),...constant(-256),0x83] : [];
        return [...keep,...value,...mask(bits),...(bits===8?[0x84]:[]),...set(op.r)];
    }
    const queue=[entry], code=new Map();
    function decode(at) {
        const unsupported=()=>fail("Unsupported instruction at RVA 0x"+at.toString(16));
        if(frontend) {
            const end=sections.find(([lo,hi])=>at>=lo && at<hi)[1];
            const ins=frontend(image.subarray(at,Math.min(at+15,end)),base+BigInt(at),reg,constant,unsupported);
            const {op,bits,sub,rm,r,value,length}=ins, p=at+length;
            const next=bytes=>({bytes,to:[p]});
            if(op===0x90 && length===1) return next([]);
            if(op>=0xb8 && op<=0xbf) return next(put(rm,bits,constant(value)));
            if(op>=0x50 && op<=0x57) return next([...reg(4),...constant(8),0x7d,...set(4),
                ...put({mem:reg(4)},64,reg(rm.r))]);
            if(op===0x25) return next([...reg(0),...constant(value),0x83,...mask(bits),...set(0)]);
            if([0x74,0x75,0x73,0xeb].includes(op)) {
                const target=p+Number(BigInt.asIntN(8,value));
                return {bytes:[],to:op===0xeb?[target]:[target,p],
                    test:op===0x74?reg(zero):[...reg(op===0x73?carry:zero),0x45]};
            }
            return emit(op,bits,sub,rm,r,()=>value,()=>value,()=>value,next,unsupported);
        }
        let p=at;
        const byte=()=>view.getUint8(p++);
        const i8=()=>view.getInt8(p++);
        const i32=()=>{p+=4;return view.getInt32(p-4,true);};
        let op=byte(), rex=0;
        if((op&0xf0)===0x40) { rex=op; op=byte(); }
        const bits=rex&8?64:32, ext=(rex&1)*8;
        const next=bytes=>({bytes,to:[p]});
        if(op>=0xb8 && op<=0xbf) {
            const value=bits===64?view.getBigUint64(p,true):u32(p);
            p+=bits/8;
            return next([...constant(value),...set(op-0xb8+ext)]);
        }
        if(op>=0x50 && op<=0x57) return next([...reg(4),...constant(8),0x7d,...set(4),
            ...put({mem:reg(4)},64,reg(op-0x50+ext))]);
        if(op===0x25) return next([...reg(0),...constant(i32()),0x83,...mask(bits),...set(0)]);
        if([0x74,0x75,0x73,0xeb].includes(op)) {
            const delta=i8();
            return {bytes:[],to:op===0xeb?[p+delta]:[p+delta,p],
                test:op===0x74?reg(zero):[...reg(op===0x73?carry:zero),0x45]};
        }
        if(op===15) op=0xf00|byte();
        const m=byte(), mod=m>>6, sub=(m>>3)&7, r={r:sub+((rex&4)<<1)};
        let rm={r:(m&7)+ext};
        if(mod!==3) {
            let mem=reg(rm.r);
            if((m&7)===4) {
                const sib=byte(), index=((sib>>3)&7)+((rex&2)<<2);
                if(mod===0 && (sib&7)===5) unsupported();
                mem=reg((sib&7)+ext);
                if(index!==4) mem.push(...reg(index),...constant(sib>>6),0x86,0x7c);
            }
            if(!mod && (m&7)===5) {
                const delta=i32();
                if([0xc6,0x81,0x83,0xc1].includes(op)) unsupported();
                mem=constant(base+BigInt(p+delta));
            } else if(mod) mem.push(...constant(mod===1?i8():i32()),0x7c);
            rm={mem};
        }
        if(!rex && [0x88,0x8a,0xc6,0xfb6].includes(op) &&
            (rm.r>=4 || ([0x88,0x8a].includes(op) && r.r>=4))) unsupported();
        return emit(op,bits,sub,rm,r,byte,i8,i32,next,unsupported);
    }
    function emit(op,bits,sub,rm,r,byte,i8,i32,next,unsupported) {
        const a=get(rm,bits), b=r ? get(r,bits) : [];
        const write=value=>next(put(rm,bits,value));
        switch(op) {
            case 0x8b: return next(put(r,bits,a));
            case 0x89: return write(b);
            case 0x8d: if(!rm.mem) unsupported(); return next(put(r,bits,rm.mem));
            case 0x8a: return next(put(r,8,get(rm,8)));
            case 0x88: return next(put(rm,8,get(r,8)));
            case 0xfb6: return next(put(r,bits,get(rm,8)));
            case 0xc6: if(sub) unsupported(); return next(put(rm,8,constant(byte())));
            case 0x31: return write([...a,...b,0x85]);
            case 0x85: return next([...a,...b,0x83,0x50,...set(zero)]);
            case 0x39: return next([...a,...b,0x54,...set(carry),...a,...b,0x51,...set(zero)]);
            case 0x81: case 0x83: {
                const imm=constant(op===0x83?i8():i32());
                if(sub===7) return next([...a,...imm,...mask(bits),0x51,...set(zero),
                    ...a,...imm,...mask(bits),0x54,...set(carry)]);
                const operator={1:0x84,4:0x83,5:0x7d}[sub];
                if(!operator) unsupported();
                return write([...a,...imm,operator]);
            }
            case 0xd1: case 0xc1:
                if(sub!==5) unsupported();
                return write([...a,...constant(op===0xd1?1:Number(byte())&(bits-1)),0x88]);
            case 0xf7:
                if(sub===2) return write([...a,...constant(-1),0x85]);
                if(sub===3) return write([...constant(0),...a,0x7d]);
                unsupported();
                break;
            case 0xff:
                if(sub===2) return next([...get(rm,64),...reg(1),...reg(2),...reg(8),...reg(9),0x10,0,...set(0)]);
                if(sub===4) return {bytes:[...get(rm,64),...reg(1),...reg(2),...reg(8),...reg(9),0x10,0,0x1a,0],to:[]};
                if(sub<2) return next([...put(rm,bits,[...a,...constant(1),sub?0x7d:0x7c]),...a,0x50,...set(zero)]);
                unsupported();
                break;
            default: unsupported();
        }
    }
    while(queue.length) {
        const at=queue.pop();
        if(code.has(at)) continue;
        if(code.size>=256 || !sections.some(([lo,hi])=>at>=lo && at<hi)) fail("Code outside supported range");
        const ins=decode(at);
        code.set(at,{...ins,index:code.size});
        queue.push(...ins.to);
    }
    // The instruction dispatcher uses a nested block per decoded address.
    const body=[2,16,0x7e,4,0x7f,...constant(base+BigInt(memory.buffer.byteLength-8)),...set(4),
        0x41,...leb(1000000),...set(fuel),0x03,0x40,...reg(fuel),0x45,0x04,0x40,0,0x0b,
        ...reg(fuel),0x41,1,0x6b,...set(fuel)];
    for(const ins of code.values()) body.push(2,0x40);
    body.push(...reg(pc),0x0e,...leb(code.size));
    for(let i=0;i<code.size;i++) body.push(...leb(i));
    body.push(...leb(code.size));
    for(const {bytes,to,test,index} of code.values()) {
        body.push(0x0b,...bytes);
        if(!to.length) continue;
        for(const target of to) {
            const n=code.get(target).index;
            body.push(0x41,(n&127)|128,n>>7);
        }
        if(to.length===2) body.push(...test,0x1b);
        body.push(...set(pc),0x0c,...leb(code.size-index-1));
    }
    body.push(0x0b,0x0b);
    const section=(n,a)=>[n,...leb(a.length),...a];
    const binary=Uint8Array.from([0,97,115,109,1,0,0,0,
        ...section(1,[2,96,5,126,126,126,126,126,1,126,96,0,0]),
        ...section(2,[2,1,109,1,97,0,0,1,109,1,109,2,0,...leb(pages)]),
        ...section(3,[1,1]),...section(7,[1,3,114,117,110,0,1]),
        ...section(10,[1,...leb(body.length),...body])]);
    const {instance}=await WebAssembly.instantiate(binary,{m:{a:api,m:memory}});
    try { instance.exports.run(); } catch(e) { if(e!==exit) throw e; }
    return {output,exit:exit.code,instructions:code.size,calls};
}
