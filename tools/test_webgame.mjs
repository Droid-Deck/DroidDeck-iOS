import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {runInNewContext} from "node:vm";

const events = [], messages = [], timers = [];
let mount, ready, flushed;
const FS = {
    write(stream, buffer, offset, length) { return length; },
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
const window = {FS,addEventListener(type,f) { if (type==="DOMContentLoaded") ready=f; }};
runInNewContext(readFileSync(new URL("../app/webgame.js",import.meta.url),"utf8"),{
    window,FS,location:{search:"?steamid=8400"},URLSearchParams,console:{},TextDecoder,TextEncoder,isSecureContext:true,crossOriginIsolated:true,
    document:{head:element(),body:element(),createElement:element,getElementById:()=>canvas,addEventListener(){}},
    webkit:{messageHandlers:{deck:{postMessage:x=>messages.push(x)}}},
    setInterval:f=>{mount=f;},clearInterval(){},setTimeout:f=>timers.push(f),
    KeyboardEvent:Event,MouseEvent:Event,WheelEvent:Event
});
mount();
ready();
window.deckInput("pad",0x1001,0,255,-32768,32767,0,-32768);
assert.deepEqual(events.map(e=>e.keyCode),[65,87,38,40,13,32]);
window.deckInput("pad",0x1001,0,255,-32768,32767,0,-32768);
assert.equal(events.length,6);
window.deckInput("pad",0,0,0,0,0,0,0);
assert.equal(events.length,12);
assert.ok(events.slice(6).every(e=>e.type==="keyup"));
events.length=0;
window.deckInput("mouse",20,-10,0,1);
window.deckInput("mouse",0,0,0,1);
window.deckInput("mouse",0,0,0,0);
assert.deepEqual(events.map(e=>e.type),["mousemove","mousedown","mouseup"]);
assert.equal(events[0].clientX,310);
assert.equal(events[0].clientY,145);
window.deckInput("text",65,65,1);
assert.deepEqual(events.slice(3).map(e=>e.keyCode),[16,65,65,16]);
const data = new Uint8Array(132);
data.set(new TextEncoder().encode("exit_42"),4);
FS.write({path:"/save.bin"},data,4,128);
assert.equal(timers.length,0);
assert.equal(FS.write({path:"/DDSTEAM.BIN"},data,4,128),128);
timers.shift()();
assert.equal(messages.at(-1).exit,undefined);
flushed(null);
assert.equal(messages.at(-1).exit,42);
console.log("WebGame input and guest exit passed");
