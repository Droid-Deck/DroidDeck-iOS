import {readFileSync,writeFileSync,mkdirSync,copyFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
import wabt from 'wabt';
import {decode,lower} from './adapter.mjs';
import {verify} from './verify.mjs';

process.chdir(fileURLToPath(new URL('.',import.meta.url)));
const read = name=>readFileSync(name,'utf8');
const fixtures = ['kernel','variant'].map(name=>[read(name+'.ir'),JSON.parse(read(name+'.json'))]);
const [[text,expected],[other]] = fixtures;
const compiler = await wabt();
for (const pair of fixtures) console.log(await verify(compiler,...pair));
await assert.rejects(verify(compiler,other,expected),/Mismatch/);
assert.throws(()=>lower(decode(text.replace('Lshl','UnknownOp'),0x401040)),/Unsupported/);
assert.throws(()=>lower(decode(text.replace('NEQ','EQ'),0x401040)),/Unsupported/);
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
