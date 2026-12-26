import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {runInNewContext} from "node:vm";

const events = [], messages = [], timers = [];
let mount, ready, flushed, writes=0;
const FS = {
    write(stream, buffer, offset, length) { writes++; return length; },
    syncfs(populate, callback) {
        assert.equal(populate,false);
        flushed = callback;
    }
};
const element = () => ({style:{},append(){}});
const canvas = {
    dispatchEvent(event) { events.push(event); },
    getBoundingClientRect() { return {left:100,top:0,width:400,height:300}; }
};
class Event {
    constructor(type,options) { Object.assign(this,{type},options); }
}
class Context {
    constructor(id) { this.canvas={id}; }
    drawImage() {}
    putImageData() {}
}
let now=100;
class GL extends Context { flush() {} }
const window = {FS,CanvasRenderingContext2D:Context,WebGL2RenderingContext:GL,addEventListener(type,f) { if (type==="DOMContentLoaded") ready=f; }};
let status=404;
class XMLHttpRequest {
    open(method,url,async) { assert.deepEqual([method,url,async],["GET","steam/ownership",false]); }
    send() { this.status=status; this.responseText=Buffer.alloc(4116,42).toString("base64"); }
}
const location={search:"?steamid=8400"};
const webConsole={};
runInNewContext(readFileSync(new URL("../app/webgame.js",import.meta.url),"utf8"),{
    window,FS,location,URLSearchParams,XMLHttpRequest,atob,console:webConsole,TextDecoder,TextEncoder,isSecureContext:true,crossOriginIsolated:true,performance:{now:()=>now},
    document:{head:element(),body:element(),createElement:element,getElementById:()=>canvas,addEventListener(){}},
    webkit:{messageHandlers:{deck:{postMessage:x=>messages.push(x)}}},
    setInterval:f=>{mount=f;},clearInterval(){},setTimeout:f=>timers.push(f),
    KeyboardEvent:Event,MouseEvent:Event,WheelEvent:Event
});
const gl = new Context("boxedwine-webgl-canvas-0"), sdl = new Context("canvas");
new Context("cursor").putImageData();
assert.equal(messages.length,0);
gl.putImageData();
assert.deepEqual([...messages.pop().frames],[100]);
now=110; gl.drawImage();
now=135; sdl.putImageData();
now=210; gl.drawImage();
assert.deepEqual([...messages.pop().frames],[110,210]);
now=720; gl.putImageData();
assert.equal(messages.pop().source,"putImageData");
now=850; new GL("canvas").flush();
assert.equal(messages.pop().source,"flush");
mount();
const block = 256*1024, pages = [];
const node = {};
FS.create = (name,mode) => {
    assert.deepEqual([name,mode],["/peggle.zip",0o444]);
    return node;
};
FS.createDataFile("/","peggle.zip",new Uint8Array(new Uint32Array([block+3]).buffer));
const request = XMLHttpRequest.prototype;
const {open,send} = request;
request.open = function(method,url,async) {
    assert.equal(async,false);
    pages.push(url);
    this.responseText = Buffer.alloc(url==="page/0" ? block : 3,url==="page/0" ? 1 : 2).toString("base64");
};
request.send = function() { this.status=200; };
const result = new Uint8Array(8);
assert.equal(node.usedBytes,block+3);
assert.equal(node.stream_ops.read(null,result,1,7,block-2),5);
assert.deepEqual([...result],[0,1,1,2,2,2,0,0]);
assert.equal(node.stream_ops.read(null,result,0,1,0),1);
assert.equal(node.stream_ops.read(null,result,0,1,block+3),0);
assert.deepEqual(pages,["page/0","page/1"]);
Object.assign(request,{open,send});
ready();
window.deckInput("pad",0x1001,0,255,-32768,32767,0,-32768);
assert.deepEqual(events.map(e=>e.keyCode).sort((a,b)=>a-b),[13,32,38,40,65,87]);
window.deckInput("pad",0x1001,0,255,-32768,32767,0,-32768);
assert.equal(events.length,6);
window.deckInput("pad",0,0,0,0,0,0,0);
assert.equal(events.length,12);
assert.ok(events.slice(6).every(e=>e.type==="keyup"));
events.length=0;
location.search="?steamid=48000";
ready();
window.deckInput("pad",0x5000,0,0,-32768,0,0,0);
assert.deepEqual(events.map(e=>e.keyCode),[38,17,37]);
window.deckInput("pad",0,0,0,0,0,0,0);
assert.equal(events.length,6);
assert.ok(events.slice(3).every(e=>e.type==="keyup"));
events.length=0;
location.search="?steamid=219150";
ready();
window.deckInput("pad",0x1000,0,255,0,32767,32000,0);
assert.deepEqual(events.map(e=>e.type),["mousemove","mousedown","keydown","keydown"]);
assert.equal(events[0].clientX,400);
assert.deepEqual(events.slice(2).map(e=>e.keyCode),[87,13]);
window.deckInput("pad",0,0,0,0,0,0,0);
assert.deepEqual(events.slice(-3).map(e=>e.type),["mouseup","keyup","keyup"]);
events.length=0;
ready();
window.deckInput("mouse",20,-10,0,1);
window.deckInput("mouse",0,0,0,1);
window.deckInput("mouse",0,0,0,0);
assert.deepEqual(events.map(e=>e.type),["mousemove","mousedown","mouseup"]);
assert.equal(events[0].clientX,310);
assert.equal(events[0].clientY,145);
canvas.width=1280;
canvas.height=720;
window.deckInput("mouse",320,0,0,0);
assert.equal(events.at(-1).clientX,410);
window.deckInput("text",65,65,1);
assert.deepEqual(events.slice(-4).map(e=>e.keyCode),[16,65,65,16]);
const data = new Uint8Array(132);
const stream = {path:"/ddsteam.bin"};
data.set(new TextEncoder().encode("ownership"),4);
assert.equal(FS.write(stream,data,4,128),0);
assert.equal(stream.stream_ops,undefined);
status=200;
assert.equal(FS.write(stream,data,4,128),128);
assert.equal(writes,0);
const tail=new Uint8Array(8);
assert.equal(stream.stream_ops.read(stream,tail,0,8,4112),4);
assert.deepEqual([...tail],[42,42,42,42,0,0,0,0]);
data.fill(0);
data.set(new TextEncoder().encode("exit_42"),4);
FS.write({path:"/save.bin"},data,4,128);
assert.equal(timers.length,0);
assert.equal(FS.write({path:"/DDSTEAM.BIN"},data,4,128),128);
timers.shift()();
assert.equal(messages.at(-1).exit,undefined);
flushed(null);
assert.equal(messages.at(-1).exit,42);
for (let n=0;n<502;n++) webConsole.log("progress");
webConsole.error("wine: Unhandled page fault on read access");
assert.equal(messages.at(-1),"guest-fault");
console.log("WebGame input and guest exit passed");
