// Carries the page's Authentication service messages to Steam's web API and hands the answers back unchanged.
(() => {
  const SERVICE_RESPONSE = 147;
  const PROTO = 0x80000000;
  const bytes = (b64) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  const b64 = (u8) => { let s = ''; for (const c of u8) s += String.fromCharCode(c); return btoa(s); };
  const readVarint = (u, p) => { let v = 0n, s = 0n; for (;;) { const b = u[p.i++]; v |= BigInt(b & 127) << s; if (b < 128) return v; s += 7n; } };
  const varint = (n) => { const o = []; let v = BigInt(n); do { let b = Number(v & 127n); v >>= 7n; if (v) b |= 128; o.push(b); } while (v); return o; };

  function parse(packet) {
    const view = new DataView(packet.buffer, packet.byteOffset);
    const headerLength = view.getUint32(4, true);
    const header = packet.subarray(8, 8 + headerLength);
    const out = { body: packet.subarray(8 + headerLength), job: null, method: '' };
    for (const p = { i: 0 }; p.i < header.length;) {
      const tag = Number(readVarint(header, p)), field = tag >> 3, wire = tag & 7;
      if (wire === 0) readVarint(header, p);
      else if (wire === 1) { if (field === 10) out.job = header.slice(p.i, p.i + 8); p.i += 8; }
      else if (wire === 5) p.i += 4;
      else {
        const n = Number(readVarint(header, p));
        if (field === 12) out.method = new TextDecoder().decode(header.subarray(p.i, p.i + n));
        p.i += n;
      }
    }
    return out;
  }
  function answer(request, eresult, body) {
    const header = [];
    if (request.job) header.push((11 << 3) | 1, ...request.job);
    header.push(13 << 3, ...varint(eresult));
    const out = new Uint8Array(8 + header.length + body.length);
    const view = new DataView(out.buffer);
    view.setUint32(0, (SERVICE_RESPONSE | PROTO) >>> 0, true);
    view.setUint32(4, header.length, true);
    out.set(header, 8);
    out.set(body, 8 + header.length);
    return out;
  }
  // On the phone the app makes the request; on the PC serve.py does.
  globalThis.__native = async (name, args) => {
    const app = globalThis.webkit?.messageHandlers?.steam;
    if (app) return app.postMessage({ name, args });
    return (await fetch('/__native', { method: 'POST', body: JSON.stringify({ name, args }) })).json();
  };
  globalThis.__carry = async (packet64) => {
    const request = parse(bytes(packet64));
    const m = /^Authentication[.](\w+)#(\d+)$/.exec(request.method);
    if (!m) return answer(request, 2, new Uint8Array());
    const r = await __native('auth', { method: m[1], version: +m[2], body: b64(request.body) });
    __carried.push(m[1] + '=' + r.eresult);
    return answer(request, r.eresult, bytes(r.body));
  };
  globalThis.__carried = []; globalThis.__toBase64 = b64;
})();
