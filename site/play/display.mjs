// ghostty-vt.wasm is the unmodified binary from npm ghostty-web@0.4.0
// (Ghostty 5714ed07 plus Coder's WASM API patch). See both ghostty*.LICENSE files.
// SHA-256: d6f0326f1874ad2ce9f289e3a4a0c5f3507d4cb38d8747e4b287def470a0c60a
// Only our encoder writes to the VT. Cartridge bytes never become terminal input.
const glyphs = ' ▘▝▀▖▌▞▛▗▚▐▜▄▙▟█';
const masks = new Map([...glyphs].map((g, mask) => [g.codePointAt(0), mask]));
const encoder = new TextEncoder();
let modulePromise;

function loadVT() {
  return modulePromise ??= (async () => {
    const response = await fetch(new URL('./ghostty-vt.wasm', import.meta.url), {
      mode: 'same-origin', redirect: 'error',
    });
    if (!response.ok) throw new Error(`Ghostty: HTTP ${response.status}`);
    return WebAssembly.compile(await response.arrayBuffer());
  })();
}

function color(bytes, i) {
  return bytes[i] << 16 | bytes[i + 1] << 8 | bytes[i + 2];
}

function distance(a, b) {
  const r = (a >> 16) - (b >> 16), g = (a >> 8 & 255) - (b >> 8 & 255);
  const d = (a & 255) - (b & 255);
  return r * r + g * g + d * d;
}

// Same nearest-palette-pair rule and tie order as src/render/quadrant.zig.
function quadrant(p, out) {
  let mask = 0, fg = p[0], bg = p[0];
  for (let k = 1; k < 4; k++) {
    if (p[k] === bg) continue;
    if (mask && fg !== p[k]) {
      let best = Infinity;
      for (let i = 0; i < 3; i++) for (let j = i + 1; j < 4; j++) {
        let cost = 0, bits = 0;
        for (let n = 0; n < 4; n++) {
          const a = distance(p[n], p[i]), b = distance(p[n], p[j]);
          cost += Math.min(a, b);
          if (b < a) bits |= 1 << n;
        }
        if (cost < best) { best = cost; mask = bits; fg = p[j]; bg = p[i]; }
      }
      break;
    }
    fg = p[k]; mask |= 1 << k;
  }
  // Prefer a singleton foreground, or upper-left ink for a two/two split.
  const n = (mask & 1) + (mask >> 1 & 1) + (mask >> 2 & 1) + (mask >> 3 & 1);
  if (n > 2 || (n === 2 && !(mask & 1))) { mask ^= 15; [fg, bg] = [bg, fg]; }
  out[0] = mask; out[1] = fg; out[2] = bg;
}

function sgr(c) { return `${c >> 16};${c >> 8 & 255};${c & 255}`; }
function samples(length, count) {
  return Uint32Array.from({ length: count }, (_, i) => Math.floor((i + 0.5) * length / count));
}

function grid(width, height, mode) {
  const quad = mode === 'quadrant';
  const cols = Math.min(80, Math.ceil(width / (quad ? 2 : 1)));
  const rows = Math.max(1, Math.min(60, Math.ceil(height / 2), Math.round(height * cols / width / 2)));
  const sw = cols * (quad ? 2 : 1), sh = rows * 2;
  const xs = samples(width, sw), ys = samples(height, sh);
  const cells = new Int32Array(cols * rows * 3).fill(-1);
  const p = new Int32Array(4), next = new Int32Array(3);
  const surface = typeof OffscreenCanvas === 'undefined'
    ? Object.assign(document.createElement('canvas'), { width: sw, height: sh })
    : new OffscreenCanvas(sw, sh);
  const ctx = surface.getContext('2d');
  const image = ctx.createImageData(sw, sh);
  image.data.fill(255);

  function update(rgb, full, ansi) {
    let text = '', lastFg = -1, lastBg = -1, changed = false;
    for (let y = 0; y < rows; y++) {
      let contiguous = false;
      for (let x = 0; x < cols; x++) {
        const col = quad ? 2 * x : x;
        const a = ys[y * 2] * width, b = ys[y * 2 + 1] * width;
        const top = color(rgb, (a + xs[col]) * 3), bottom = color(rgb, (b + xs[col]) * 3);
        if (quad) {
          p[0] = top; p[1] = color(rgb, (a + xs[col + 1]) * 3);
          p[2] = bottom; p[3] = color(rgb, (b + xs[col + 1]) * 3);
          quadrant(p, next);
        } else { next[0] = 3; next[1] = top; next[2] = bottom; }
        const i = (y * cols + x) * 3;
        const [mask, fg, bg] = next;
        if (!full && mask === cells[i] && fg === cells[i + 1] && bg === cells[i + 2]) {
          contiguous = false; continue;
        }
        changed = true;
        cells.set(next, i);
        if (!ansi) continue;
        if (!contiguous) text += `\x1b[${y + 1};${x + 1}H`;
        if (fg !== lastFg || bg !== lastBg) text += `\x1b[38;2;${sgr(fg)};48;2;${sgr(bg)}m`;
        lastFg = fg; lastBg = bg; text += glyphs[mask]; contiguous = true;
      }
    }
    return { changed, text };
  }

  function paint(view, target) {
    for (let i = 0; i < cols * rows; i++) {
      const j = i * 16;
      // ghostty-web 0.4.0 RenderCell: LE codepoint, fg RGB, bg RGB, flags/padding.
      const mask = view ? masks.get(view[j] | view[j + 1] << 8) : cells[i * 3];
      const fg = view ? color(view, j + 4) : cells[i * 3 + 1];
      const bg = view ? color(view, j + 7) : cells[i * 3 + 2];
      const start = (Math.floor(i / cols) * 2 * sw + i % cols * (quad ? 2 : 1)) * 4;
      for (let n = 0; n < 4; n += quad ? 1 : 2) {
        const c = mask & (1 << n) ? fg : bg;
        const k = start + ((n >> 1) * sw + (n & 1)) * 4;
        image.data[k] = c >> 16; image.data[k + 1] = c >> 8 & 255; image.data[k + 2] = c & 255;
      }
    }
    ctx.putImageData(image, 0, 0);
    target.imageSmoothingEnabled = false;
    target.drawImage(surface, 0, 0, width, height);
  }
  return { cols, rows, update, paint };
}

// Each grid owns its WASM instance, including its scratch memory. Dropping the
// instance releases everything on resize/destroy, even after an allocation trap.
function terminal(module, cols, rows) {
  const e = new WebAssembly.Instance(module, { env: { log() {} } }).exports;
  const handle = e.ghostty_terminal_new(cols, rows), count = cols * rows;
  const viewport = e.ghostty_wasm_alloc_u8_array(count * 16);
  // Each cell can require CUP, two truecolor SGRs in one CSI, and a UTF-8 glyph.
  const capacity = count * 64, input = e.ghostty_wasm_alloc_u8_array(capacity);
  if (!handle || !viewport || !input) throw new Error('Ghostty allocation failed');
  return text => {
    const { read, written } = encoder.encodeInto(text, new Uint8Array(e.memory.buffer, input, capacity));
    if (read !== text.length) throw new Error('Ghostty frame too large');
    e.ghostty_terminal_write(handle, input, written);
    e.ghostty_render_state_update(handle);
    if (e.ghostty_render_state_get_viewport(handle, viewport, count) < 0) throw new Error('Ghostty viewport failed');
    e.ghostty_render_state_mark_clean(handle);
    return new Uint8Array(e.memory.buffer, viewport, count * 16);
  };
}

export async function createDisplay(canvas) {
  const ctx = canvas.getContext('2d', { alpha: false });
  if (!ctx) throw new Error('Canvas 2D unavailable');
  let image, blocks, vt, module, requested = false, destroyed = false;
  let lastMode, w, h;
  function draw(rgb, width, height, mode) {
    if (destroyed) return;
    if (!['pixels', 'halfblock', 'quadrant'].includes(mode)) throw new RangeError('Unknown display mode');
    if (!Number.isSafeInteger(width) || !Number.isSafeInteger(height) || width < 1 || height < 1 ||
        width * height > 4194304 || !ArrayBuffer.isView(rgb) || rgb.BYTES_PER_ELEMENT !== 1 ||
        rgb.length !== width * height * 3) throw new RangeError('Expected packed RGB24');
    if (width !== w || height !== h || mode !== lastMode) {
      if (canvas.width !== width) canvas.width = width;
      if (canvas.height !== height) canvas.height = height;
      blocks = vt = image = undefined;
      w = width; h = height; lastMode = mode;
      if (mode === 'pixels') { image = ctx.createImageData(w, h); image.data.fill(255); }
      else blocks = grid(w, h, mode);
    }
    if (image) {
      for (let i = 0, j = 0; i < rgb.length; i += 3, j += 4) {
        image.data[j] = rgb[i]; image.data[j + 1] = rgb[i + 1]; image.data[j + 2] = rgb[i + 2];
      }
      ctx.putImageData(image, 0, 0); return;
    }
    if (!requested) {
      requested = true;
      loadVT().then(m => { if (!destroyed) module = m; }).catch(() => {});
    }
    let full = false;
    if (module && !vt) {
      try { vt = terminal(module, blocks.cols, blocks.rows); full = true; }
      catch { module = undefined; }
    }
    const { changed, text } = blocks.update(rgb, full, !!vt);
    if (!changed) return;
    let view;
    if (vt) {
      try { view = vt(text); }
      catch { vt = module = undefined; }
    }
    blocks.paint(view, ctx);
  }
  return { draw, destroy() { destroyed = true; image = blocks = vt = module = undefined; } };
}
