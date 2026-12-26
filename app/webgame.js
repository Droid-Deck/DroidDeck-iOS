(() => {
    let lines = 0;
    function log(...values) {
        if (String(values[0]).includes("JIT batching")) return;
        if (String(values[0]).includes("Showing Window")) document.getElementById("startup")?.remove();
        if (lines++ < 500) webkit.messageHandlers.deck.postMessage(values.join(" ").slice(0,500));
    }
    for (const key of ["log","warn","error"]) console[key] = log;
    window.addEventListener("error", e => log(e.message, e.lineno));
    window.addEventListener("unhandledrejection", e => log(e.reason));
    const hook = setInterval(() => {
        if (!window.FS?.write) return;
        clearInterval(hook);
        const write = FS.write;
        FS.write = function(stream, buffer, offset, length, position, own) {
            if (length === 128 && stream.path?.toLowerCase().endsWith("/ddsteam.bin")) {
                const request = new TextDecoder().decode(buffer.slice(offset,offset+length)).split("\0")[0];
                if (/^[A-Za-z0-9_]{1,100}$/.test(request)) {
                    const xhr = new XMLHttpRequest();
                    xhr.open("GET","steam/"+request,false);
                    xhr.send();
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
        startup.textContent = "Starting Peggle Deluxe…";
        document.body.append(startup);
        const canvas = document.getElementById("canvas");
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
                const key = c==="⌫"?"Backspace":c.toLowerCase();
                const code = c==="⌫"?key:"Key"+c;
                const keyCode = c==="⌫"?8:c.charCodeAt(0);
                const fire = type => canvas.dispatchEvent(new KeyboardEvent(type,{bubbles:true,cancelable:true,key,code,keyCode,which:keyCode}));
                fire("keydown");
                setTimeout(()=>fire("keyup"),90);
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
