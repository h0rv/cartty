# Browser player

The static page is in `site/play/`. Opening the landing page or play page does not download a game core. Choosing a cartridge starts a worker with the same native bridge as the CLI, compiled to WebAssembly. The TIC build includes Lua only. No game, shell, compiler, or package manager is included.

Pixels go directly to canvas. Half blocks and quadrants load the local Ghostty VT module from `ghostty-web` 0.4.0 to process ANSI output. These modes have a canvas fallback. They do not require shared memory or special response headers. URLs are fetched directly by the browser. There is no upload or proxy service.

## Build and test

A source checkout with its TIC dependencies initialized can rebuild the cores with `mise exec emsdk@6.0.13 -- web/build-pico.sh` and `mise exec emsdk@6.0.13 -- web/build-tic.sh`. When updating the shipped TIC binary, update the matching relinking kit and license notices in `site/play/licenses/` as well.

To test the UI, serve `site/` over HTTP, then run:

```sh
npm ci --prefix web
CHROME=/path/to/chrome PLAYER_URL=http://localhost:8000/play/ npm test --prefix web
```

Set `CARTTY_TEST_CART` to also test a local cartridge through the file picker. The deployed Pages workflow tests the assembled site before publishing it. `pico-smoke.html` and `tic-smoke.html` exercise each core separately.
