(() => {
    // Boxedwine shares its output canvas between software blits and WebGL swaps.
    const context = window.CanvasRenderingContext2D?.prototype;
    if (context) {
        let pending = [], last = 0;
        for (const method of ["drawImage","putImageData","transferFromImageBitmap","flush"]) {
            const proto = method==="flush" ? window.WebGL2RenderingContext?.prototype :
                method==="transferFromImageBitmap" ? window.ImageBitmapRenderingContext?.prototype : context;
            const draw = proto?.[method];
            if (!draw) continue;
            proto[method] = function(...args) {
                const result = draw.apply(this,args);
                if (this.canvas.id!==(method==="flush" ? "canvas" : "boxedwine-webgl-canvas-0")) return result;
                const now = performance.now();
                pending.push(now);
                if (now-last>=100 || pending.length>=60) {
                    webkit.messageHandlers.deck.postMessage({frames:pending,source:method});
                    pending=[];
                    last=now;
                }
                return result;
            };
        }
    }
    let lines = 0;
    function log(...values) {
        if (String(values[0]).includes("wine: Unhandled page fault"))
            webkit.messageHandlers.deck.postMessage("guest-fault");
        if (String(values[0]).includes("JIT batching")) return;
        if (String(values[0]).includes("Showing Window") && document.getElementById("startup")) {
            document.getElementById("startup").remove();
            webkit.messageHandlers.deck.postMessage("mounted");
        }
        if (lines++ < 500) webkit.messageHandlers.deck.postMessage(values.join(" ").slice(0,500));
    }
    for (const key of ["log","warn","error"]) console[key] = log;
    window.addEventListener("error", e => log(e.message, e.lineno));
    window.addEventListener("unhandledrejection", e => log(e.reason));
    const hook = setInterval(() => {
        if (!window.FS?.write) return;
        clearInterval(hook);
        const create = FS.createDataFile;
        FS.createDataFile = function(dir,name,bytes,...args) {
            if (dir!=="/" || name!=="peggle.zip" || bytes?.length!==4)
                return create.call(this,dir,name,bytes,...args);
            const size = new DataView(bytes.buffer,bytes.byteOffset,4).getUint32(0,true);
            const node = FS.create("/"+name,0o444);
            node.usedBytes = size;
            const pages = new Map(), block = 256*1024;
            node.stream_ops = {...node.stream_ops,write:undefined,mmap:undefined,read(stream,out,start,count,pos) {
                const end = Math.min(pos+count,size);
                let copied = 0;
                while (pos<end) {
                    const index = Math.floor(pos/block);
                    let bytes = pages.get(index);
                    if (!bytes) {
                        let xhr;
                        for (let attempt=0;attempt<3;attempt++) {
                            xhr = new XMLHttpRequest();
                            xhr.open("GET","page/"+index,false);
                            try { xhr.send(); } catch { continue; }
                            if (xhr.status===200) break;
                        }
                        if (xhr.status!==200) {
                            webkit.messageHandlers.deck.postMessage("guest-fault");
                            throw new FS.ErrnoError(29);
                        }
                        const raw = atob(xhr.responseText);
                        if (raw.length!==Math.min(block,size-index*block)) throw new FS.ErrnoError(29);
                        bytes = new Uint8Array(raw.length);
                        for (let i=0;i<raw.length;i++) bytes[i]=raw.charCodeAt(i);
                        if (pages.size>=32) pages.delete(pages.keys().next().value);
                    } else pages.delete(index);
                    pages.set(index,bytes);
                    const n = Math.min(end-pos,block-pos%block);
                    out.set(bytes.subarray(pos%block,pos%block+n),start+copied);
                    pos += n;
                    copied += n;
                }
                return copied;
            }};
            log("Paged archive",name,size);
        };
        const write = FS.write;
        FS.write = function(stream, buffer, offset, length, position, own) {
            if (length === 128 && stream.path?.toLowerCase().endsWith("/ddsteam.bin")) {
                const request = new TextDecoder().decode(buffer.slice(offset,offset+length)).split("\0")[0];
                if (/^exit_\d{1,10}$/.test(request)) {
                    const exit = Number(request.slice(5));
                    setTimeout(() => FS.syncfs(false, error => {
                        if (error) log("Save flush failed",error);
                        webkit.messageHandlers.deck.postMessage({exit});
                    }),0);
                    return length;
                }
                if (/^[A-Za-z0-9_]{1,100}$/.test(request)) {
                    const xhr = new XMLHttpRequest();
                    xhr.open("GET","steam/"+request,false);
                    xhr.send();
                    if (request==="ownership") {
                        if (xhr.status!==200) return 0;
                        const bytes = Uint8Array.from(atob(xhr.responseText), c=>c.charCodeAt(0));
                        if (bytes.length!==4116) return 0;
                        // Keep the signed reply on this open handle and out of the persistent filesystem.
                        stream.stream_ops = {...stream.stream_ops,read(s,out,start,count,pos) {
                            const data = bytes.subarray(pos,pos+count);
                            out.set(data,start);
                            return data.length;
                        }};
                        return length;
                    }
                    const reply = new Uint8Array(128);
                    if (xhr.status===200) reply.set(new TextEncoder().encode(xhr.responseText).slice(0,127));
                    return write.call(this,stream,reply,0,128,position,false);
                }
            }
            return write.apply(this,arguments);
        };
        log("Steam transport ready");
    },20);
    window.addEventListener("DOMContentLoaded", () => {
        const meta = document.createElement("meta");
        meta.name = "viewport";
        meta.content = "width=device-width,initial-scale=1,user-scalable=no,viewport-fit=cover";
        document.head.append(meta);
        const css = document.createElement("style");
        css.textContent = `#controls,#console,hr,body>h1{display:none!important}
        body,#app,#dropzone{padding:0!important;margin:0!important;background:black!important;color:white;touch-action:none}
        #app{position:fixed;inset:0} .emscripten_border{border:none!important} canvas{touch-action:none}`;
        document.head.append(css);
        const startup = document.createElement("div");
        startup.id = "startup";
        startup.style.cssText = "position:fixed;inset:0;display:grid;place-items:center;background:black;color:white;font:17px system-ui;z-index:9999";
        startup.textContent = "Starting Windows game…";
        document.body.append(startup);
        const canvas = document.getElementById("canvas");
        const special = {8:"Backspace",9:"Tab",13:"Enter",16:"ShiftLeft",17:"ControlLeft",18:"AltLeft",
            27:"Escape",32:"Space",37:"ArrowLeft",38:"ArrowUp",39:"ArrowRight",40:"ArrowDown",46:"Delete",
            160:"ShiftLeft",161:"ShiftRight",162:"ControlLeft",163:"ControlRight",164:"AltLeft",165:"AltRight"};
        function keyEvent(vk, down, character, shift=false) {
            const code = special[vk] || (vk>=65 && vk<=90?"Key"+String.fromCharCode(vk):
                vk>=48 && vk<=57?"Digit"+String.fromCharCode(vk):vk>=112 && vk<=123?"F"+(vk-111):"");
            const key = character?String.fromCharCode(character):vk===32?" ":special[vk] || String.fromCharCode(vk).toLowerCase();
            canvas.dispatchEvent(new KeyboardEvent(down?"keydown":"keyup",{bubbles:true,cancelable:true,
                key,code,keyCode:vk,which:vk,shiftKey:shift}));
        }
        let x=0.5,y=0.5,buttons=0;
        let held = new Set();
        const app = new URLSearchParams(location.search).get("steamid");
        function updatePad(bits,lt,rt,lx,ly,rx,ry) {
            // Boxedwine's guest exposes keyboard and mouse only.
            if (!["8400","48000","219150"].includes(app)) return;
            const next = new Set();
            if (app==="48000") {
                rx=lx; ry=ly;
                if (bits&0x1000) next.add(38);
                if (bits&0x4000 || rt>120) next.add(17);
                if (bits&0x8000) next.add(13);
            } else {
                if (lx < -11000) next.add(65);
                if (lx > 11000) next.add(68);
                if (ly > 11000) next.add(87);
                if (ly < -11000) next.add(83);
                if (bits&0x1000) next.add(13);
                if (app==="219150") {
                    if (bits&0x4000) next.add(32);
                    if (bits&0x100) next.add(16);
                    const aim = Math.hypot(rx,ry)>10000;
                    const dx = aim ? (0.5-x)*(canvas.width||800)+rx/160 : 0;
                    const dy = aim ? (0.5-y)*(canvas.height||600)-ry/160 : 0;
                    window.deckInput("mouse",dx,dy,0,(rt>120?1:0)|(lt>120?2:0));
                    rx=ry=0;
                } else if (lt>120 || rt>120 || bits&0x300) next.add(32);
            }
            if (rx < -11000 || bits&4) next.add(37);
            if (rx > 11000 || bits&8) next.add(39);
            if (ry > 11000 || bits&1) next.add(38);
            if (ry < -11000 || bits&2) next.add(40);
            if (bits&0x2010) next.add(27);
            for (const key of held) if (!next.has(key)) keyEvent(key,false);
            for (const key of next) if (!held.has(key)) keyEvent(key,true);
            held = next;
        }
        window.deckInput = (kind,a,b,c,d,e,f,g) => {
            if (kind==="pad") return updatePad(a,b,c,d,e,f,g);
            if (kind==="key") return keyEvent(a,b);
            if (kind==="text") {
                if (c) keyEvent(16,true);
                keyEvent(a,true,b,!!c);
                keyEvent(a,false,b,!!c);
                if (c) keyEvent(16,false);
                return;
            }
            if (kind!=="mouse") return;
            const rect=canvas.getBoundingClientRect();
            const width=canvas.width||800, height=canvas.height||600;
            x=Math.max(0,Math.min(1-1/width,x+a/width));
            y=Math.max(0,Math.min(1-1/height,y+b/height));
            const pos={bubbles:true,cancelable:true,view:window,clientX:rect.left+x*rect.width,
                clientY:rect.top+y*rect.height,buttons:d};
            if (a || b) canvas.dispatchEvent(new MouseEvent("mousemove",pos));
            for (const [bit,button] of [[1,0],[2,2],[4,1]]) {
                if ((buttons^d)&bit) canvas.dispatchEvent(new MouseEvent(d&bit?"mousedown":"mouseup",{...pos,button}));
            }
            if (c) canvas.dispatchEvent(new WheelEvent("wheel",{...pos,deltaY:-c,deltaMode:1}));
            buttons=d;
        };
        webkit.messageHandlers.deck.postMessage("pad-ready");
        const keys = document.createElement("div");
        keys.style.cssText = "position:fixed;left:4vw;bottom:12px;z-index:100;display:grid;grid-template-columns:repeat(3,40px);gap:3px";
        document.body.append(keys);
        const toggle = document.createElement("button");
        toggle.textContent = "⌨";
        toggle.style.cssText = "grid-column:span 3;height:38px;font:24px system-ui;border:none;border-radius:8px;background:#232630;color:white";
        keys.append(toggle);
        for (const c of "ABCDEFGHIJKLMNOPQRSTUVWXYZ⌫") {
            const button = document.createElement("button");
            button.style.cssText = "height:36px;font:17px system-ui;background:#333845;color:white;border-radius:6px;border:none";
            button.textContent = c;
            button.hidden = true;
            button.onclick = () => {
                const keyCode = c==="⌫"?8:c.charCodeAt(0);
                keyEvent(keyCode,true);
                setTimeout(()=>keyEvent(keyCode,false),90);
            };
            keys.append(button);
        }
        toggle.onclick = () => {
            for (const button of keys.children) if (button!==toggle) button.hidden=!button.hidden;
        };
        let aiming = null;
        let clicking = false;
        for (const event of ["touchstart","touchmove","touchend","touchcancel"]) {
            document.addEventListener(event, e => {
                if (keys.contains(e.target)) return;
                const p = e.changedTouches[0];
                if (!p || clicking) return;
                e.preventDefault();
                e.stopImmediatePropagation();
                if (event==="touchstart" && aiming===null) {
                    const bounds = canvas.getBoundingClientRect();
                    if (p.clientX<bounds.left || p.clientX>=bounds.right) return;
                    aiming = p.identifier;
                }
                if (aiming!==p.identifier) return;
                if (event==="touchcancel") { aiming=null; return; }
                const fire = type => canvas.dispatchEvent(new MouseEvent(type,{bubbles:true, cancelable:true,
                    clientX:p.clientX,clientY:p.clientY,button:0,buttons:type==="mousedown"?1:0,view:window}));
                fire("mousemove");
                if (event==="touchend") {
                    aiming = null;
                    clicking = true;
                    setTimeout(() => {
                        fire("mousedown");
                        setTimeout(() => { fire("mouseup"); clicking=false; },90);
                    },110);
                }
            },{capture:true,passive:false});
        }
        log("ready",isSecureContext,crossOriginIsolated);
    });
})();
