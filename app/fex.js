async function fexFrontend(wasm) {
    const {instance}=await WebAssembly.instantiate(wasm);
    const {memory,buffer,decode}=instance.exports;
    const bytes=new Uint8Array(memory.buffer);
    const names=new TextDecoder();
    const allowed={
        0x25:"AND",0x31:"XOR",0x39:"CMP",0x73:"JNB",0x74:"JZ",0x75:"JNZ",
        0x81:"OR AND SUB CMP",0x83:"OR AND SUB CMP",0x85:"TEST",0x88:"MOV",
        0x89:"MOV",0x8a:"MOV",0x8b:"MOV",0x8d:"LEA",0x90:"XCHG",0xb6:"MOVZX",0xc1:"SHR",
        0xc6:"MOV",0xd1:"SHR",0xeb:"JMP",0xf7:"NOT NEG",0xff:"CALL JMP INC DEC"
    };
    return (source,pc,reg,constant,fail)=>{
        bytes.set(source,buffer());
        const result=decode(source.length);
        if(!result) fail();
        const m=new Uint32Array(memory.buffer,result,32);
        const [length,,raw,str,width,,modrm]=m;
        const name=names.decode(bytes.subarray(str,bytes.indexOf(0,str)));
        const expected=raw>=0xb8 && raw<=0xbf?"MOV":raw>=0x50 && raw<=0x57?"PUSH":allowed[raw];
        if(!expected?.split(" ").includes(name) || ![1,3,4].includes(width)) fail();
        const bits=1<<(width+2), op=raw===0xb6?0xfb6:raw;
        function operand(i) {
            const [kind,a,b,scale,lo,hi]=m.subarray(i,i+6);
            const value=BigInt.asIntN(64,(BigInt(hi)<<32n)|BigInt(lo));
            if(kind===0) return null;
            if(kind===1 && a<16 && !b) return {r:a};
            if(kind===2 && a<16) return {mem:reg(a)};
            if(kind===7 || kind===9) return {value};
            if(kind===5) return {mem:constant(pc+BigInt(length)+value)};
            if(kind===3 && a<16) return {mem:[...reg(a),...constant(value),0x7c]};
            if(kind===10 && (a<16 || a===255) && (b<16 || b===255)) {
                const mem=constant(value);
                if(a!==255) mem.push(...reg(a),0x7c);
                if(b!==255) mem.push(...reg(b),...constant(scale),0x7e,0x7c);
                return {mem};
            }
            fail();
        }
        const dest=operand(8), src=operand(14), imm=operand(20);
        const reverse=[0x8b,0x8d,0x8a,0xfb6].includes(op);
        const sub=(modrm>>3)&7;
        const rm=reverse || (op===0xff && sub>=2)?src:dest;
        let value=imm?.value ?? src?.value;
        if(op===0x83) value=BigInt.asIntN(8,value);
        if(op===0x81) value=BigInt.asIntN(32,value);
        return {length,op,bits,sub,rm,r:reverse?dest:src?.value===undefined?src:null,value};
    };
}
