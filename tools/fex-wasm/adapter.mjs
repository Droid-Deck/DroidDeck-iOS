export function decode(dump, address) {
  const body = dump.split('IR-pre 0x' + address.toString(16) + ':')[1]?.split('@@@@@')[0];
  if (!body) throw Error('Missing pre-optimization IR');
  const ops = body.trim().split('\n').map(line => {
    const m = /^\(?%(\d+)(?:\(([RV]\d+)\))?(?: i(\d+))?\)? (?:= )?(\w+)(?: (.*))?$/.exec(line.trim());
    if (!m) throw Error('Cannot parse ' + line);
    const [,id,reg,width,op,tail] = m;
    const args = tail ? tail.split(', ').map(s => s.replace(/^(%\d+) i\d+$/, '$1')) : [];
    return {id:'%'+id, reg:reg?.startsWith('R')?Number(reg.slice(1)):reg, width:Number(width || 0), op, args};
  });
  return {version:1, ops};
}

export function lower({version, ops}, win64=false, guest=null) {
  const x86=guest?.bits===32;
  const regs=Array.from({length:8},(_,i)=>'r'+i);
  if (version !== 1) throw Error('Unknown IR version');
  const blocks = ops.filter(x=>x.op==='BeginBlock').map(x=>x.args[0]);
  if (!blocks.length || (!win64 && blocks.length!==2)) throw Error('Expected loop and exit');
  const locals = new Set(['r0','r1','r2','r4','r7','af','pf','nzcv']);
  const vectors = new Set();
  const code = [];
  const emit = s => code.push(s);
  const get = key => {
    if (!locals.has(key)) throw Error('Undefined local '+key);
    return '(local.get $'+key+')';
  };
  const set = (key,expr) => {
    locals.add(key);
    emit('(local.set $'+key+' '+expr+')');
  };
  const c = n => '(i64.const '+n+')';
  const u32 = e => '(i64.and '+e+' '+c('0xffffffff')+')';
  const addr = (e,size=8,write=false) => guest ? '(call $address '+e+' '+c(size)+' (i32.const '+Number(write)+'))' : '(i32.wrap_i64 '+e+')';
  const saved = guest ? [3,5,6,7,12,13,14,15].map(i=>'r'+i) : [];
  if (x86) {
    for (const key of regs) set(key,'(local.get $arg_'+key+')');
  } else if (guest) {
    for (const r of saved) set(r,'(global.get $saved_'+r+')');
    set('r0','(local.get $rax)');
    set('r4','(local.get $rsp)');
    for (const i of [1,2,8,9]) set('r'+i,'(local.get $arg'+i+')');
  } else {
    set(win64?'r1':'r0', '(i64.extend_i32_u (local.get $seed))');
    set(win64?'r2':'r1', '(i64.extend_i32_u (local.get $count))');
    set('r4', c(8192));
  }
  if (!guest) set('r7', c(4096));
  const blockId = target => {
    const index = blocks.indexOf(target);
    if (index<0) throw Error('Unsupported block target');
    return c(index);
  };
  if (win64) {
    set('block', guest && !x86?'(local.get $resume)':c(0));
    emit('(loop $dispatch');
  }
  let zeroOnly = false;
  let flagsValid=false;
  let carryValid=false;
  let branches=0, returns=0;
  for (const {id,reg,width,op,args:operands} of ops) {
    let args=operands;
    const [a,b,d] = args;
    const fail = () => { throw Error('Unsupported '+op+' '+args.join(', ')); };
    const imm = s => /^#0x[a-f0-9]+$/.test(s) ? s.slice(1) : fail();
    const put = e => set(id,width===32 ? u32(e) : e);
    const bin = command => '(i64.'+command+' '+get(a)+' '+get(b)+')';
    const requireFlags = () => { if (!flagsValid) fail(); };
    switch (op) {
      case 'IRHeader': case 'CodeBlock': case 'GuestOpcode': break;
      case 'EndBlock':
        if (win64) emit('unreachable ))');
        break;
      case 'BeginBlock':
        if (win64) {
          if (x86) flagsValid=carryValid=false;
          zeroOnly=false;
          emit('(if (i64.eq '+get('block')+' '+blockId(a)+') (then');
        } else if (a===blocks[0]) emit('(loop $again');
        break;
      case 'Jump':
        if (!win64) fail();
        set('block',blockId(a));
        emit('(br $dispatch)');
        break;
      case 'LoadNamedVectorConstant':
        if (!guest || width!==128 || a!=='vectorzero') fail();
        vectors.add(id);
        put('(v128.const i64x2 0 0)');
        break;
      case 'LoadRegister':
        if (guest && b==='FPR' && width===128) {
          vectors.add(id);
          put(get('V'+Number(imm(a))));
          break;
        }
        if (b!=='GPR') fail();
        put(get('r'+Number(imm(a))));
        break;
      case 'StoreRegister':
        if (guest && width===128 && /^V\d+$/.test(reg) && vectors.has(a)) {
          vectors.add(reg);
          set(reg,get(a));
          break;
        }
        if (!locals.has('r'+reg)) fail();
        set('r'+reg,get(a));
        break;
      case 'Constant': case 'InlineConstant': put(c(imm(a))); break;
      case 'InlineEntrypointOffset': case 'EntrypointOffset':
        if (!guest || width!==(x86?32:64)) fail();
        put(c(BigInt.asUintN(width,guest.base+BigInt(guest.entry)+BigInt(imm(a)))));
        break;
      case 'Bfi': {
        const bits=BigInt(imm(a)), shift=BigInt(imm(b));
        if (!bits || shift+bits>BigInt(width)) fail();
        const mask=((1n<<bits)-1n)<<shift;
        put('(i64.or (i64.and '+get(d)+' '+c(BigInt.asUintN(64,~mask))+') '+
            '(i64.and (i64.shl '+get(args[3])+' '+c(shift)+') '+c(mask)+'))');
        break;
      }
      case 'Bfe': {
        const mask=(1n<<BigInt(imm(a)))-1n;
        put('(i64.and (i64.shr_u '+get(d)+' '+c(imm(b))+') '+c(mask)+')');
        break;
      }
      case 'Lshl': case 'Lshr': case 'And': case 'Or': case 'Xor': case 'Add': case 'Sub':
        put(bin(({Lshl:'shl',Lshr:'shr_u'})[op] || op.toLowerCase()));
        break;
      case 'Not': put('(i64.xor '+get(a)+' '+c(-1)+')'); break;
      case 'Orlshl': case 'Orlshr': case 'Ornror': {
        const shift = {Orlshl:'shl',Orlshr:'shr_u',Ornror:'rotr'}[op];
        let t = '(i64.'+shift+' '+get(b)+' '+c(imm(d))+')';
        if (op==='Ornror') t='(i64.xor '+t+' '+c(-1)+')';
        put('(i64.or '+get(a)+' '+t+')');
        break;
      }
      // Dead intermediate flags may be discarded only until a new full producer.
      case 'TestNZ': {
        carryValid=false;
        flagsValid=false;
        if (!win64) fail();
        if (width!==16 && !(guest && width===8) && !(x86 && width===32)) fail();
        const result = bin('and');
        set('zero','(i64.extend_i32_u (i64.eqz (i64.and '+result+' '+c(2**width-1)+')))');
        if (x86) {
          const sign='(i64.and (i64.shl '+result+' '+c(32-width)+') '+c(0x80000000)+')';
          set('nzcv','(i64.or '+sign+' (i64.shl '+get('zero')+' '+c(30)+'))');
          flagsValid=true;
        }
        zeroOnly=true;
        break;
      }
      case 'CarryInvert':
        if (!win64 || (!zeroOnly && !guest)) fail();
        if (x86 && (flagsValid || carryValid)) {
          set('nzcv','(i64.xor '+get('nzcv')+' '+c(0x20000000)+')');
          break;
        }
        flagsValid=false;
        break;
      case 'RmifNZCV': case 'InvalidateFlags':
        if (x86 && op==='InvalidateFlags' && a==='#0x10') break;
        if (x86 && op==='RmifNZCV' && (d==='#0x1' || d==='#0x2')) {
          carryValid=d==='#0x2' && b==='#0x3f' && locals.has(a);
          if (carryValid) set('nzcv','(i64.shl (i64.and '+get(a)+' '+c(1)+') '+c(29)+')');
          flagsValid=false;
          break;
        }
        if (win64 && (op!=='InvalidateFlags' || a!=='#0x10')) fail();
        flagsValid=false;
        break;
      case 'AtomicFetchAdd':
        // A single synchronous executor owns this private memory.
        if (!x86 || width!==32 || args.length!==2 || !(guest.memory.buffer instanceof ArrayBuffer)) fail();
        put('(i64.load32_u '+addr(get(b),4,true)+')');
        emit('(i64.store32 '+addr(get(b),4,true)+' (i64.add '+get(id)+' '+get(a)+'))');
        break;
      case 'AddWithFlags':
        carryValid=false;
        put(bin('add'));
        flagsValid=false;
        zeroOnly=x86 && width===32;
        if (zeroOnly) set('zero','(i64.extend_i32_u (i64.eqz '+get(id)+'))');
        break;
      case 'AndWithFlags':
        carryValid=false;
        if (!x86 || width!==32) fail();
        put(bin('and'));
        set('zero','(i64.extend_i32_u (i64.eqz '+get(id)+'))');
        zeroOnly=true;
        flagsValid=false;
        break;
      case 'SubNZCV': case 'SubWithFlags': {
        carryValid=false;
        zeroOnly=false;
        if (op==='SubNZCV' && !x86) {
          flagsValid=false;
          if (!win64) break;
          if (width!==16 && !(guest && width===8)) fail();
          set('zero','(i64.extend_i32_u (i64.eqz (i64.and '+bin('sub')+' '+c(2**width-1)+')))');
          zeroOnly=true;
          break;
        }
        if (guest && width===64) {
          put(bin('sub'));
          flagsValid=false;
          break;
        }
        if (width!==32 && !(op==='SubNZCV' && (width===8 || width===16))) fail();
        const align=e=>width===32?u32(e):u32('(i64.shl '+e+' '+c(32-width)+')');
        const x=align(get(a)), y=align(get(b));
        set(id,align(bin('sub')));
        const z=get(id);
        const n='(i64.and '+z+' '+c('0x80000000')+')';
        const zero='(i64.shl (i64.extend_i32_u (i64.eqz '+z+')) '+c(30)+')';
        const carry='(i64.shl (i64.extend_i32_u (i64.ge_u '+x+' '+y+')) '+c(29)+')';
        const ov='(i64.shr_u (i64.and (i64.and (i64.xor '+x+' '+y+') (i64.xor '+x+' '+z+')) '+c('0x80000000')+') '+c(3)+')';
        set('nzcv','(i64.or (i64.or '+n+' '+zero+') (i64.or '+carry+' '+ov+'))');
        flagsValid=true;
        if (x86) {
          set('zero','(i64.extend_i32_u (i64.eqz '+get(id)+'))');
          zeroOnly=true;
        }
        break;
      }
      case 'StorePF': case 'StoreAF': set(op.slice(-2).toLowerCase(),get(a)); break;
      case 'LoadPF': case 'LoadAF': put(get(op.slice(-2).toLowerCase())); break;
      case 'LoadNZCV': requireFlags(); put(get('nzcv')); break;
      case 'NZCVSelect': {
        if (x86 && zeroOnly && (a==='EQ' || a==='NEQ')) {
          const test=a==='EQ'?'(i32.wrap_i64 '+get('zero')+')':'(i64.eqz '+get('zero')+')';
          put('(select '+get(b)+' '+get(d)+' '+test+')');
          break;
        }
        if (x86 && ['UGE','ULT'].includes(a) && !flagsValid && ops.some(o=>o.op==='RmifNZCV' && o.args[0]===id && o.args[2]==='#0x2')) {
          // INC preserves carry. Leave it undefined so any actual consumer fails closed.
          break;
        }
        requireFlags();
        if (a!=='ULT' && a!=='FU') fail();
        const test='(i64.and '+get('nzcv')+' '+c(a==='ULT'?'0x20000000':'0x10000000')+')';
        put('(select '+get(b)+' '+get(d)+' (i64.'+(a==='ULT'?'eq':'ne')+' '+test+' '+c(0)+'))');
        break;
      }
      case 'Parity':
        if (b!=='#0x0'||d!=='#0x0') fail();
        put('(i64.and (i64.popcnt (i64.and '+get(a)+' '+c(255)+')) '+c(1)+')');
        break;
      case 'LoadDF': put(c(1)); break;
      case 'LoadContext':
        if (x86 && guest.fs && width===32 && a==='GPR' && b==='#0x3e8') {
          put(c(guest.fs));
          break;
        }
        if (width!==8 || a!=='GPR' || Number(imm(b))<1016 || Number(imm(b))>1029) fail();
        put('(i64.load8_u (i32.const '+imm(b)+'))');
        break;
      case 'CondJump':
        if (win64) {
          const condition=args[4];
          if (args.join()!==['%Invalid','%Invalid',d,args[3],condition,'Invalid','#0x1'].join()) fail();
          let test;
          if (condition==='EQ' || condition==='NEQ') {
            if (!zeroOnly) fail();
            test=condition==='EQ'?'(i32.wrap_i64 '+get('zero')+')':'(i64.eqz '+get('zero')+')';
          } else if (x86 && (condition==='PL' || condition==='MI')) {
            requireFlags();
            test='(i64.'+(condition==='PL'?'eq':'ne')+' (i64.and '+get('nzcv')+' '+c(0x80000000)+') '+c(0)+')';
          } else {
            if (!x86 || !/^[US](LT|GE|GT|LE)$/.test(condition)) fail();
            if (!carryValid || !['ULT','UGE'].includes(condition)) requireFlags();
            const signed=condition.startsWith('S'), relation=condition.slice(1);
            const bit=signed?0x80000000:0x20000000;
            const mask=bit+(relation==='LT' || relation==='GE'?0:0x40000000);
            const cmp=relation==='GE' || relation==='GT'?'eq':'ne';
            const flags=get('nzcv');
            const value=signed?'(i64.xor '+flags+' (i64.shl (i64.and '+flags+' '+c(0x10000000)+') '+c(3)+'))':flags;
            test='(i64.'+cmp+' (i64.and '+value+' '+c(mask)+') '+c(signed?0:bit)+')';
          }
          set('block','(select '+blockId(d)+' '+blockId(args[3])+' '+test+')');
          emit('(br $dispatch)');
          branches++;
          break;
        }
        requireFlags();
        if (args.join()!==['%Invalid','%Invalid',...blocks,'NEQ','Invalid','#0x1'].join() || branches++) fail();
        emit('(br_if $again (i64.eqz (i64.and '+get('nzcv')+' '+c('0x40000000')+'))))');
        break;
      case 'LoadMem':
      case 'StoreMem': {
        const write=op==='StoreMem';
        if (args.length===(write?8:7) && args.at(-1)==='#0x0') args=args.slice(0,-1);
        if (x86 && a==='FPR' && width===64 && args.slice(write?4:3).join()==='i64,SXTX,#0x1') {
          const offset=write?args[3]:d;
          const ea=u32('(i64.add '+get(write?d:b)+' '+(offset==='%Invalid'?c(0):get(offset))+')');
          if (write) emit('(i64.store '+addr(ea,8,true)+' (i64x2.extract_lane 0 '+get(b)+'))');
          else {
            vectors.add(id);
            put('(v128.load64_zero '+addr(ea,8)+')');
          }
          break;
        }
        if (x86 && a==='GPR' && width===32 && args.slice(write?4:3).join()==='i8,SXTX,#0x1') {
          const offset=write?args[3]:d;
          const ea=u32('(i64.add '+get(write?d:b)+' '+(offset==='%Invalid'?c(0):get(offset))+')');
          if (write) emit('(i64.store32 '+addr(ea,4,true)+' '+get(b)+')');
          else put('(i64.load32_u '+addr(ea,4)+')');
          break;
        }
        if (guest && write && a==='FPR' && width===128 && args.slice(4).join()==='i128,SXTX,#0x1') {
          emit('(v128.store '+addr('(i64.add '+get(d)+' '+get(args[3])+')',16,true)+' '+get(b)+')');
          break;
        }
        if (!guest || a!=='GPR' || width!==64 || args.slice(write?4:3).join()!=='i8,SXTX,#0x1') fail();
        const address=addr('(i64.add '+get(write?d:b)+' '+get(write?args[3]:d)+')',8,write);
        if (write) emit('(i64.store '+address+' '+get(b)+')');
        else put('(i64.load '+address+')');
        break;
      }
      case 'LoadMemTSO':
        if (x86 && a==='GPR' && width===8 && args.slice(2).join()==='%Invalid,i8,SXTX,#0x1') {
          put('(i64.load8_u '+addr(get(b),1)+')');
          break;
        }
        if (x86 && a==='GPR' && width===32 && /^%Invalid,i(8|32),SXTX,#0x1$/.test(args.slice(2).join())) {
          put('(i64.load32_u '+addr(get(b),4)+')');
          break;
        }
        if (guest && a==='GPR' && width===64 && /^%Invalid,i(8|64),SXTX,#0x1$/.test(args.slice(2).join())) {
          put('(i64.load '+addr(get(b))+')');
          break;
        }
        if (a!=='GPR'||args.slice(2).join()!=='%Invalid,i16,SXTX,#0x1'||width!==16) fail();
        put('(i64.load16_u '+addr(get(b),2)+')');
        break;
      case 'StoreMemTSO':
        if (x86 && a==='GPR' && [8,16].includes(width) && args.slice(3).join()==='%Invalid,i8,SXTX,#0x1') {
          emit('(i64.store'+width+' '+addr(get(d),width/8,true)+' '+get(b)+')');
          break;
        }
        if (a!=='GPR'||(args.slice(3).join()!=='%Invalid,i8,SXTX,#0x1' &&
            !(x86 && width===32 && args.slice(3).join()==='%Invalid,i32,SXTX,#0x1'))||![32,64].includes(width)) fail();
        emit('(i64.store'+(width===32?'32':'')+' '+addr(get(d),width/8,true)+' '+get(b)+')');
        break;
      case 'Push':
        if (x86 && a==='i32') {
          put('(i64.sub '+get(d)+' '+c(4)+')');
          emit('(i64.store32 '+addr(get(id),4,true)+' '+get(b)+')');
          break;
        }
        if (a!=='i64') fail();
        put('(i64.sub '+get(d)+' '+c(8)+')');
        emit('(i64.store '+addr(get(id),8,true)+' '+get(b)+')');
        break;
      case 'RMWHandle': put(get(a)); break;
      case 'AllocateGPR': put(c(0)); break;
      case 'Pop':
        if (x86 && a==='i32') {
          set(d,'(i64.load32_u '+addr(get(b),4)+')');
          set(b,u32('(i64.add '+get(b)+' '+c(4)+')'));
          break;
        }
        if (a!=='i64') fail();
        set(d,'(i64.load '+addr(get(b))+')');
        set(b,'(i64.add '+get(b)+' '+c(8)+')');
        break;
      case 'ExitFunction':
        if (x86) {
          const kind=['None','Call','Return'].indexOf(b);
          if (kind<0) fail();
          emit('(return '+[u32(get(a)),c(kind),...regs.map(key=>u32(get(key)))].join(' ')+')');
          returns++;
          break;
        }
        if (guest && b==='Call') {
          for (const r of saved) emit('(global.set $saved_'+r+' '+get(r)+')');
          emit('(return '+[get(a),get('r4'),get('r0'),get('r1'),get('r2'),get('r8'),blockId(args[3]),get(d),get('r9')].join(' ')+')');
          branches++;
          break;
        }
        if (b!=='Return'||(!guest && returns)) fail();
        returns++;
        emit('(return '+get(a)+' '+get('r4')+(win64?' '+get('r0'):'')+(guest?(' '+c(0)).repeat(6):'')+')');
        break;
      default: fail();
    }
  }
  if (!returns||(!guest && !branches)) throw Error('Incomplete control flow');
  if (win64) emit('unreachable ) unreachable');
  const signature = guest ? '(import "pe" "memory" (memory 1)) '+
    saved.map(r=>'(global $saved_'+r+' (export "'+r+'") (mut i64) (i64.const 0))').join(' ')+
    '(func $heap (param $va i64) (param $size i64) (result i32) (local $p i32) (local $delta i64) '+
    '(local.set $p (i32.const '+guest.heapTable+')) (loop $next '+
      '(if (i64.eqz (i64.load (local.get $p))) (then unreachable)) '+
      '(local.set $delta (i64.sub (local.get $va) (i64.load (local.get $p)))) '+
      '(if (i64.lt_u (local.get $delta) (i64.extend_i32_u (i32.load offset=8 (local.get $p)))) (then '+
        '(if (i64.gt_u (i64.add (local.get $delta) (local.get $size)) (i64.extend_i32_u (i32.load offset=8 (local.get $p)))) (then unreachable)) '+
        '(return (i32.add (i32.load offset=12 (local.get $p)) (i32.wrap_i64 (local.get $delta)))))) '+
      '(local.set $p (i32.add (local.get $p) (i32.const 16))) (br $next)) unreachable) '+
    (x86?'(global $lastVA (export "lastVA") (mut i64) (i64.const 0)) ':'')+
    '(func $address (param $va i64) (param $size i64) (param $write i32) (result i32) (local $off i64) '+
    (x86?'(global.set $lastVA (local.get $va)) ':'')+
    (x86 && guest.fs ? '(local.set $off (i64.sub (local.get $va) '+c(guest.fs)+')) '+
      '(if (i64.le_u (local.get $off) (i64.sub '+c(guest.tebSize)+' (local.get $size))) '+
      '(then (return (i32.add (i32.const '+guest.tebOffset+') (i32.wrap_i64 (local.get $off)))))) ' : '')+
    '(local.set $off (i64.sub (local.get $va) '+c(guest.stackBase)+')) '+
    '(if (i64.le_u (local.get $off) (i64.sub '+c(guest.stackSize)+' (local.get $size))) '+
      '(then (return (i32.add (i32.const '+guest.stackOffset+') (i32.wrap_i64 (local.get $off)))))) '+
    '(local.set $off (i64.sub (local.get $va) '+c(guest.base)+')) '+
    '(if (i64.gt_u (local.get $off) (i64.sub '+c(guest.image.length)+' (local.get $size))) (then (return (call $heap (local.get $va) (local.get $size))))) '+
    '(if (local.get $write) (then '+
      guest.dataSections.filter(s=>s.writable).map(s=>
        '(if (i32.and (i64.ge_u (local.get $off) '+c(s.start)+') (i64.le_u (i64.add (local.get $off) (local.get $size)) '+c(s.end)+')) '+
        '(then (return (i32.wrap_i64 (local.get $off)))))').join(' ')+
    ' unreachable)) (i32.wrap_i64 (local.get $off))) ' +
    (x86 ? '(func (export "run") '+regs.map(r=>'(param $arg_'+r+' i64)').join(' ')+' (result'+' i64'.repeat(10)+')' :
    '(func (export "run") (param $resume i64) (param $rsp i64) (param $rax i64) '+
    '(param $arg1 i64) (param $arg2 i64) (param $arg8 i64) (param $arg9 i64) (result i64 i64 i64 i64 i64 i64 i64 i64 i64)') :
    '(memory (export "memory") 1) (func (export "run") (param $seed i32) (param $count i32) (result i64 i64'+(win64?' i64':'')+')';
  return '(module '+signature+'\n'+
    [...locals].map(k=>'(local $'+k+(vectors.has(k)?' v128)':' i64)')).join(' ')+'\n'+code.join('\n')+'))';
}
