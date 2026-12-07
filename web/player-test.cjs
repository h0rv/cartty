// Run with playwright-core available and serve site/ at PLAYER_URL.
const { chromium } = require("playwright-core");
const assert = require("node:assert/strict");
const { readFile } = require("node:fs/promises");
const path = require("node:path");
(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME,
    headless: true,
  });
  try {
    const page = await browser.newPage(),
      requests = [],
      errors = [];
    page.on("request", (r) => requests.push(r.url()));
    page.on("pageerror", (e) => errors.push(e.message));
    await page.goto(process.env.PLAYER_URL);
    assert(!requests.some((u) => /\.(?:wasm|tic|p8)$/.test(u)));
    const fixture = (n) => path.resolve(__dirname, "../tests/fixtures", n);
    const url = "https://cartridge.example/pulse.tic";
    await page.route(url, async (r) =>
      r.fulfill({
        body: await readFile(fixture("pulse.tic")),
        headers: {
          "Access-Control-Allow-Origin": "*",
          "Content-Type": "application/octet-stream",
        },
      }),
    );
    async function drawn() {
      await page.waitForFunction(
        () =>
          document
            .querySelector("#status")
            .textContent.startsWith("Playing ") &&
          document
            .querySelector("canvas")
            .getContext("2d")
            .getImageData(0, 0, 128, 128)
            .data.some((b, i) => i % 4 !== 3 && b > 0),
        {},
        { timeout: 10000 },
      );
    }
    const buf = await readFile(fixture("pulse.p8"));
    await page.evaluate(
      (bytes) => {
        const dt = new DataTransfer();
        dt.items.add(new File([Uint8Array.from(bytes)], "pulse.p8"));
        window.dispatchEvent(new DragEvent("drop", { dataTransfer: dt }));
      },
      [...buf],
    );
    await drawn();
    assert(
      !requests.some(
        (u) => u.endsWith("/tic.wasm") || u.endsWith("/ghostty-vt.wasm"),
      ),
    );
    for (const mode of ["halfblock", "quadrant", "pixels"]) {
      await page.selectOption("#mode", mode);
      await drawn();
    }
    await page
      .waitForResponse((r) => r.url().endsWith("ghostty-vt.wasm"), {
        timeout: 1000,
      })
      .catch(() => {});
    assert(requests.some((u) => u.endsWith("/ghostty-vt.wasm")));
    await page.click("#stop");
    await page.waitForFunction(
      () => document.querySelector("#status").textContent === "Stopped.",
    );
    await page.fill("#url", url);
    await page.click("#prompt button");
    await drawn();
    assert(requests.some((u) => u.endsWith("/tic.wasm")));
    await page.click("#sound");
    assert.equal(await page.getAttribute("#sound", "aria-pressed"), "true");
    await page.click("#stop");
    await page.waitForFunction(
      () => document.querySelector("#status").textContent === "Stopped.",
    );
    const counter = Buffer.from(`pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
function _init()
 cartdata('browser_test')
 dset(0,dget(0)+1)
end
function _draw() cls(8) end
`);
    const saved = [];
    for (let i = 0; i < 2; i++) {
      await page
        .locator("#file")
        .setInputFiles({
          name: "counter.p8",
          mimeType: "application/octet-stream",
          buffer: counter,
        });
      await drawn();
      await page.click("#stop");
      await page.waitForFunction(
        () => document.querySelector("#status").textContent === "Stopped.",
      );
      saved.push(
        await page.evaluate(() =>
          localStorage.getItem("cartty.save.pico.browser_test.p8d.txt"),
        ),
      );
    }
    assert(
      saved[0] && saved[1] && saved[0] !== saved[1],
      "Save must survive a fresh game worker",
    );
    if (process.env.CARTTY_TEST_CART) {
      await page.locator("#file").setInputFiles(process.env.CARTTY_TEST_CART);
      await drawn();
      await page.keyboard.press("KeyZ");
      await page.selectOption("#mode", "quadrant");
      await drawn();
      await page.click("#stop");
      await page.waitForFunction(
        () => document.querySelector("#status").textContent === "Stopped.",
      );
    }
    assert.deepEqual(errors, []);
    console.log(
      "Browser player: drop, URL, both consoles, modes, sound, stop and lazy loading passed.",
    );
  } finally {
    await browser.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
