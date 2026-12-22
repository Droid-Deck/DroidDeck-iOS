(async () => {  // starts script engines side by side, as pages with audio or background work do
  const made = [], n = 14; let up = 0;
  for (let i = 0; i < n; i++) {
    const w = new Worker(URL.createObjectURL(new Blob(['postMessage([...Array(1e5).keys()].map(x => ({x})).length)'])));
    made.push(w);
    await new Promise(r => { w.onmessage = () => { up++; r(); }; w.onerror = r; setTimeout(r, 3000); });
  }
  made.forEach(w => w.terminate());
  const c = new AudioContext(); await c.audioWorklet.addModule(URL.createObjectURL(new Blob(['registerProcessor("p", class extends AudioWorkletProcessor { process() { return true } })'], {type: 'text/javascript'})));
  new AudioWorkletNode(c, 'p').connect(c.destination); await new Promise(r => setTimeout(r, 500)); await c.close();
  return {asked: n, started: up, audio: 'ok'};
})()