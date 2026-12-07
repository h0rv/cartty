// Serve this directory on localhost; in a blank page's browser console run
// (await import('./display.test.mjs')).testDisplay(). No test packages needed.
export async function testDisplay() {
  const run = performance.now();
  const { createDisplay } = await import(`./display.mjs?test=${run}`);
  const check = (value, message) => { if (!value) throw new Error(message); };
  const canvas = document.createElement('canvas'), display = await createDisplay(canvas);
  const originalFetch = globalThis.fetch, OriginalInstance = WebAssembly.Instance;
  let writes = 0, firstWrite, requests = 0, ready;
  const loaded = new Promise(resolve => { ready = resolve; });
  const decoder = new TextDecoder();
  globalThis.fetch = (...args) => {
    requests++;
    check(new URL(args[0]).href === new URL('./ghostty-vt.wasm', import.meta.url).href, 'unexpected URL');
    return originalFetch(...args);
  };
  WebAssembly.Instance = class {
    constructor(...args) {
      const { exports: e } = new OriginalInstance(...args);
      this.exports = { ...e, ghostty_terminal_write(handle, ptr, len) {
        writes++;
        firstWrite ??= decoder.decode(new Uint8Array(e.memory.buffer, ptr, len));
        return e.ghostty_terminal_write(handle, ptr, len);
      } };
      ready();
    }
  };
  const get = () => [...canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height).data]
    .filter((_, i) => i % 4 !== 3).join(',');
  const draw = (...args) => display.draw(...args);
  try {
    const a = [10, 20, 30], b = [60, 70, 80];
    const rgb = Uint8Array.of(...a, ...b, ...b, ...a);
    draw(rgb, 2, 2, 'pixels');
    check(get() === rgb.join(',') && requests === 0, 'lossless pixels, no WASM fetch');
    draw(rgb, 2, 2, 'quadrant');
    check(get() === rgb.join(',') && !writes, 'synchronous first block frame');
    const timer = setInterval(() => draw(rgb, 2, 2, 'quadrant'), 10);
    let timeout;
    try { await Promise.race([loaded, new Promise((_, reject) => { timeout = setTimeout(() => reject(Error('No VT')), 5000); })]); }
    finally { clearInterval(timer); clearTimeout(timeout); }
    check(requests === 1 && firstWrite.includes('\x1b[1;1H') && firstWrite.includes('38;2;') && firstWrite.includes('▚'), 'actual VT cursor, SGR and quadrant');
    check(get() === rgb.join(','), 'VT diagonal colors');
    draw(rgb, 2, 2, 'quadrant'); check(writes === 1, 'unchanged grid skipped');
    draw(rgb, 2, 2, 'halfblock'); check(get() === rgb.join(',') && writes === 2, 'halfblock VT');
    rgb[6]++; draw(rgb, 2, 2, 'halfblock'); check(get() === rgb.join(',') && writes === 3, 'incremental halfblock');
    const four = Uint8Array.of(0,0,0, 3,0,0, 0,0,255, 0,1,255);
    draw(four, 2, 2, 'quadrant'); check(get() === '0,0,0,0,0,0,0,0,255,0,0,255', 'nearest palette pair');
    const timing = {};
    const w = 240, h = 136, frame = new Uint8Array(w * h * 3);
    for (let i = 0; i < frame.length; i++) frame[i] = i * 23;
    for (const full of [false, true]) for (const mode of ['pixels', 'halfblock', 'quadrant']) {
      const samples = [], before = writes;
      for (let n = 0; n < 110; n++) {
        if (full) {
          for (let i = 0; i < frame.length; i++) frame[i] = (i * 23 + n) & 255;
        } else frame.fill(n, 60 * w * 3, 64 * w * 3);
        const t = performance.now(); draw(frame, w, h, mode);
        if (n >= 10) samples.push(performance.now() - t);
      }
      if (mode !== 'pixels') check(writes - before === 110, 'benchmark must use VT for every changed frame');
      samples.sort((a,b) => a-b); timing[`${mode}/${full ? 'full' : 'partial'}`] = { medianMs: samples[50], p95Ms: samples[95] };
    }
    display.destroy(); draw(rgb, 2, 2, 'pixels'); check(canvas.width === w, 'no draws after destroy');
    // Simulate an unavailable optional asset using a fresh module cache.
    const fallback = await (await import(`./display.mjs?offline=${run}`)).createDisplay(canvas);
    globalThis.fetch = async () => { throw Error('offline'); };
    fallback.draw(four, 2, 2, 'quadrant');
    await new Promise(resolve => setTimeout(resolve, 0));
    fallback.draw(rgb, 2, 2, 'halfblock'); check(get() === rgb.join(','), 'offline halfblock');
    fallback.draw(four, 2, 2, 'quadrant'); check(get() === '0,0,0,0,0,0,0,0,255,0,0,255', 'offline quadrant');
    fallback.destroy();
    return timing;
  } finally { display.destroy(); WebAssembly.Instance = OriginalInstance; globalThis.fetch = originalFetch; }
}
