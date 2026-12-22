(async () => {
  const run = async (ms, tick) => { const d = []; let last = performance.now(), end = last + ms;
    while (last < end) { tick && tick(d.length); await new Promise(requestAnimationFrame); const now = performance.now(); d.push(now - last); last = now; }
    d.sort((a, b) => a - b); return {fps: Math.round(d.length / ms * 1000), median: +d[d.length >> 1].toFixed(1), p95: +d[Math.floor(d.length * .95)].toFixed(1), worst: +d[d.length - 1].toFixed(0)}; };
  const o = {title: document.title, idle: await run(1500)};
  const areas = [...document.querySelectorAll('*')].filter(e => e.scrollHeight > e.clientHeight + 200 && /auto|scroll/.test(getComputedStyle(e).overflowY)).sort((p, q) => q.scrollHeight - p.scrollHeight);
  if (areas[0]) { const s = areas[0]; let y = s.scrollTop; o.height = s.scrollHeight; o.scroll = await run(4000, n => { s.scrollTop = Math.abs(((n * 10) % (2 * (s.scrollHeight - s.clientHeight))) - (s.scrollHeight - s.clientHeight)); }); s.scrollTop = 0; }
  return o;
})()
