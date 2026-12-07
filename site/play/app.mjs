const $ = (id) => document.getElementById(id);
const screen = $("screen"),
  status = $("status"),
  sound = $("sound");
const limit = 16 * 1024 * 1024;
let worker,
  display,
  loader,
  sequence = 0,
  finish,
  kind,
  frame,
  width,
  height;
let busy = false,
  playing = false,
  tick = 0,
  clock = 0,
  audio,
  nextAudio = 0,
  mouse = 0,
  x = 0,
  y = 0;
const held = new Set();
const keys = {
  ArrowLeft: 1,
  KeyA: 1,
  ArrowRight: 2,
  KeyD: 2,
  ArrowUp: 4,
  KeyW: 4,
  ArrowDown: 8,
  KeyS: 8,
  KeyZ: 16,
  KeyK: 16,
  KeyX: 32,
  KeyL: 32,
  KeyU: 64,
  KeyI: 128,
  Enter: 256,
};
const message = (text) => {
  status.textContent = text;
};
const prefix = (k) => "cartty.save." + k + ".";
function saves(k) {
  const out = [];
  try {
    for (let i = 0; i < localStorage.length; i++) {
      const key = localStorage.key(i);
      if (!key?.startsWith(prefix(k))) continue;
      const v = localStorage.getItem(key);
      if (v && v.length <= 1368) out.push([key.slice(prefix(k).length), v]);
    }
  } catch {}
  return out;
}
function clearInput() {
  held.clear();
  mouse = 0;
}
screen.onblur = clearInput;
window.addEventListener("blur", clearInput);
for (const [ev, on] of [
  ["keydown", true],
  ["keyup", false],
])
  screen.addEventListener(ev, (e) => {
    if (e.ctrlKey && e.code === "KeyQ") {
      e.preventDefault();
      if (on) $("stop").click();
      return;
    }
    if (!(e.code in keys) || e.ctrlKey || e.metaKey || e.altKey) return;
    e.preventDefault();
    if (on) held.add(e.code);
    else held.delete(e.code);
  });
function pointer(e) {
  if (!playing) return;
  const r = screen.getBoundingClientRect(),
    scale = Math.min(r.width / width, r.height / height);
  x = Math.max(
    0,
    Math.min(
      width - 1,
      Math.floor((e.clientX - r.left - (r.width - width * scale) / 2) / scale),
    ),
  );
  y = Math.max(
    0,
    Math.min(
      height - 1,
      Math.floor((e.clientY - r.top - (r.height - height * scale) / 2) / scale),
    ),
  );
  mouse = e.buttons & 7;
}
screen.onpointermove = pointer;
screen.onpointerup = pointer;
screen.onpointerdown = (e) => {
  screen.focus();
  screen.setPointerCapture(e.pointerId);
  pointer(e);
};
screen.onpointercancel = () => {
  mouse = 0;
};
screen.oncontextmenu = (e) => e.preventDefault();
sound.onclick = async () => {
  try {
    if (!audio) audio = new AudioContext();
    const turnOn = sound.getAttribute("aria-pressed") !== "true";
    if (turnOn) {
      await audio.resume();
      nextAudio = 0;
    } else await audio.suspend();
    sound.setAttribute("aria-pressed", String(turnOn));
    sound.textContent = turnOn ? "Sound on" : "Sound off";
  } catch {
    message("Audio is unavailable in this browser.");
  }
};
function playAudio(pcm) {
  if (!pcm.length || audio?.state !== "running") return;
  const channels = kind === "pico" ? 1 : 2,
    rate = kind === "pico" ? 22050 : 44100;
  if (nextAudio > audio.currentTime + 0.14) return;
  const b = audio.createBuffer(channels, pcm.length / channels, rate);
  for (let c = 0; c < channels; c++) {
    const dest = b.getChannelData(c);
    for (let i = 0; i < dest.length; i++)
      dest[i] = pcm[i * channels + c] / 32768;
  }
  const node = audio.createBufferSource();
  node.buffer = b;
  node.connect(audio.destination);
  nextAudio = Math.max(nextAudio, audio.currentTime + 0.012);
  node.start(nextAudio);
  nextAudio += b.duration;
}
let rafGeneration = 0;
function runLoop() {
  const current = ++rafGeneration;
  const step = (now) => {
    if (current !== rafGeneration || !playing) return;
    loopFrame(now);
    requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}
function loopFrame(now) {
  if (busy || now < clock) return;
  clock = Math.max(clock + 1000 / 60, now - 1);
  busy = true;
  let buttons = 0;
  for (const code of held) buttons |= keys[code];
  worker.postMessage({
    type: "step",
    buttons,
    x,
    y,
    mouse,
    audio: audio?.state === "running",
    save: ++tick % 60 === 0,
  });
}
async function halt() {
  if (finish) return finish.promise;
  const w = worker;
  if (!w) return;
  playing = false;
  busy = false;
  clearInput();
  ++rafGeneration;
  let resolve;
  const promise = new Promise((r) => {
    resolve = r;
  });
  const done = () => {
    clearTimeout(timer);
    w.terminate();
    if (worker === w) worker = null;
    finish = null;
    resolve();
  };
  const timer = setTimeout(done, 400);
  finish = { done, promise };
  w.postMessage({ type: "stop" });
  return promise;
}
$("stop").onclick = async () => {
  const n = ++sequence;
  loader?.abort();
  await halt();
  if (n === sequence) {
    message("Stopped.");
    $("stop").disabled = true;
  }
};
$("mode").onchange = () => {
  if (frame) display.draw(frame, width, height, $("mode").value);
  if (playing) screen.focus();
};
async function remote(raw, signal) {
  const url = new URL(raw);
  if (url.protocol !== "https:" || url.username || url.password)
    throw Error("Enter a public HTTPS URL.");
  const res = await fetch(url, {
    signal,
    credentials: "omit",
    referrerPolicy: "no-referrer",
  });
  if (!res.ok) throw Error(`Download failed (HTTP ${res.status}).`);
  if (Number(res.headers.get("content-length")) > limit)
    throw Error("Maximum cartridge size is 16 MiB.");
  const reader = res.body.getReader(),
    chunks = [];
  let length = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    length += value.length;
    if (length > limit) {
      await reader.cancel();
      throw Error("Maximum cartridge size is 16 MiB.");
    }
    chunks.push(value);
  }
  return {
    name: decodeURIComponent(url.pathname.split("/").pop()),
    bytes: await new Blob(chunks).arrayBuffer(),
  };
}
async function launch(file, url) {
  const seq = ++sequence;
  loader?.abort();
  const ac = new AbortController();
  loader = ac;
  await halt();
  if (seq !== sequence) return;
  $("stop").disabled = false;
  message("Opening cartridge…");
  try {
    if (file && file.size > limit)
      throw Error("Maximum cartridge size is 16 MiB.");
    const { name, bytes } = file
      ? { name: file.name, bytes: await file.arrayBuffer() }
      : await remote(url, ac.signal);
    if (seq !== sequence) return;
    kind = /\.p8(?:\.png)?$/i.test(name)
      ? "pico"
      : /\.tic(?:\.png)?$/i.test(name)
        ? "tic"
        : null;
    if (!kind || !bytes.byteLength)
      throw Error("Choose a .p8, .p8.png, .tic or .tic.png cartridge.");
    if (!display)
      display = await (await import("./display.mjs")).createDisplay(screen);
    if (seq !== sequence) return;
    const w = new Worker(new URL("./vm.mjs", import.meta.url), {
      type: "module",
    });
    worker = w;
    busy = false;
    tick = 0;
    frame = null;
    clock = 0;
    const fail = (text) => {
      if (worker !== w) return;
      playing = false;
      w.terminate();
      worker = null;
      finish?.done();
      message(text);
      $("stop").disabled = true;
    };
    w.onerror = (e) => fail(e.message || "Could not start the game core.");
    w.onmessage = ({ data: m }) => {
      if (worker !== w) return;
      if (m.type === "save") {
        try {
          localStorage.setItem(prefix(kind) + m.name, m.value);
        } catch {
          message(
            "Browser storage is unavailable. Saves will not survive closing this page.",
          );
        }
        return;
      }
      if (m.type === "stopped") {
        finish?.done();
        return;
      }
      if (finish || seq !== sequence) return;
      if (m.type === "error") {
        fail(m.message);
        return;
      }
      if (m.type === "ready") {
        width = m.width;
        height = m.height;
        playing = true;
        message(`Playing ${name}`);
        screen.focus();
        runLoop();
        return;
      }
      if (m.type === "frame") {
        busy = false;
        frame = m.pixels;
        try {
          display.draw(frame, width, height, $("mode").value);
          playAudio(m.sound);
        } catch (e) {
          fail(e.message);
          return;
        }
        if (m.exited) $("stop").click();
      }
    };
    w.postMessage(
      {
        type: "start",
        bytes,
        name:
          "cart." +
          (kind === "pico" ? "p8" : "tic") +
          (/\.png$/i.test(name) ? ".png" : ""),
        kind,
        saves: saves(kind),
      },
      [bytes],
    );
  } catch (e) {
    if (seq === sequence) {
      ac.abort();
      $("stop").disabled = true;
      message(
        e instanceof TypeError
          ? "Could not download this URL. Try dropping the file instead."
          : e.message,
      );
    }
  }
}
$("file").onchange = (e) => {
  const f = e.target.files[0];
  if (f) launch(f);
  e.target.value = "";
};
$("prompt").onsubmit = (e) => {
  e.preventDefault();
  launch(null, $("url").value.trim());
};
window.addEventListener("dragover", (e) => {
  e.preventDefault();
  $("term").classList.add("drag");
});
window.addEventListener("dragleave", () => {
  $("term").classList.remove("drag");
});
window.addEventListener("drop", (e) => {
  e.preventDefault();
  $("term").classList.remove("drag");
  const f = e.dataTransfer.files[0];
  if (f) launch(f);
});
