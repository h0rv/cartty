// Each cartridge gets a fresh worker. A stuck frame can be stopped without
// interrupting the browser or requiring a server to execute uploaded code.
let vm, mod, id, api, rgb, pcm, width, height, samples, kind;
let saved = new Map();
function syncSaves() {
  if (!mod.FS) return;
  for (const name of mod.FS.readdir("/saves")) {
    if (!validName(name)) continue;
    const bytes = mod.FS.readFile("/saves/" + name);
    if (bytes.length > 1024) continue;
    const value = btoa(String.fromCharCode(...bytes));
    if (saved.get(name) === value) continue;
    saved.set(name, value);
    postMessage({ type: "save", name, value });
  }
}
const validName = (name) =>
  kind === "pico"
    ? /^[a-z0-9_-]{1,64}\.p8d\.txt$/.test(name)
    : /^[a-f0-9]{32}$/i.test(name);
async function start(msg) {
  kind = msg.kind;
  const pico = kind === "pico";
  const factory = pico
    ? (await import("./pico.mjs")).default
    : (await import("./tic.mjs")).default;
  mod = await factory({ print: () => {}, printErr: () => {} });
  const wrap = (fn, ret, args) => mod.cwrap(`cartty_${kind}_${fn}`, ret, args);
  const n = "number",
    s = "string";
  api = {
    create: wrap("create", n, [s]),
    load: wrap("load", n, [n, n, n, s]),
    step: wrap("step", null, [n, n, n, n, n]),
    rgb: wrap("rgb", null, [n, n]),
    audio: wrap("audio", n, [n, n, n]),
    error: wrap("error", s, [n]),
    destroy: wrap("destroy", null, [n]),
  };
  if (!pico) api.exited = wrap("exited", n, [n]);
  if (mod.FS) {
    mod.FS.mkdir("/saves");
    for (const [name, value] of msg.saves)
      if (validName(name) && value.length <= 1368) {
        mod.FS.writeFile(
          "/saves/" + name,
          Uint8Array.from(atob(value), (ch) => ch.charCodeAt(0)),
        );
        saved.set(name, value);
      }
  }
  id = api.create("/saves");
  if (!id) throw Error("Could not start the console.");
  const ptr = mod._malloc(msg.bytes.byteLength);
  if (!ptr) throw Error("Cartridge is too large.");
  try {
    mod.HEAPU8.set(new Uint8Array(msg.bytes), ptr);
    if (!api.load(id, ptr, msg.bytes.byteLength, msg.name))
      throw Error(api.error(id) || "Invalid cartridge.");
  } finally {
    mod._free(ptr);
  }
  width = pico ? 128 : 240;
  height = pico ? 128 : 136;
  samples = pico ? 368 : 1470;
  rgb = mod._malloc(width * height * 3);
  pcm = mod._malloc(samples * 2);
  if (!rgb || !pcm) throw Error("Not enough memory to render this cartridge.");
  vm = true;
  postMessage({ type: "ready", width, height });
}
onmessage = async ({ data: m }) => {
  try {
    if (m.type === "start") return await start(m);
    if (!vm) return;
    if (m.type === "stop") {
      api.destroy(id);
      vm = false;
      syncSaves();
      postMessage({ type: "stopped" });
      close();
      return;
    }
    api.step(id, m.buttons, m.x, m.y, m.mouse);
    const error = api.error(id);
    if (error) throw Error(error);
    api.rgb(id, rgb);
    const pixels = mod.HEAPU8.slice(rgb, rgb + width * height * 3);
    const count = api.audio(id, pcm, samples);
    const sound = m.audio
      ? mod.HEAP16.slice(pcm / 2, pcm / 2 + count)
      : new Int16Array();
    if (m.save || api.exited?.(id)) syncSaves();
    postMessage({ type: "frame", pixels, sound, exited: !!api.exited?.(id) }, [
      pixels.buffer,
      sound.buffer,
    ]);
  } catch (e) {
    if (vm) {
      try {
        api.destroy(id);
        syncSaves();
      } catch {}
    }
    postMessage({ type: "error", message: String(e.message || e) });
    close();
  }
};
