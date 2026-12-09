#include "fake08_bridge.h"
#include <algorithm>
#include <array>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include "vm.h"

namespace {
namespace fs = std::filesystem;
struct Player {
    Host host;
    cartty_log_callback log = nullptr;
    void *logContext = nullptr;
    std::unique_ptr<Vm> vm;
    std::vector<unsigned char> cart;
    fs::path path;
    char error[1024]{};
    std::array<short,368> pcm{};
    size_t count = 0, cursor = 0;
    bool half = false;

    void fail(const char *message) {
        std::snprintf(error, sizeof error, "%s", message);
        count = cursor = 0;
    }
    bool start() {
        vm.reset(); // flush cartdata before creating the new Lua state
        host.latched = {};
        host.setCartDirectory(path.parent_path().string());
        count = cursor = 0;
        half = false;
        error[0] = 0;
        vm = std::make_unique<Vm>(&host);
        vm->onPrinth = log;
        vm->printhContext = logContext;
        if (vm->LoadCart(cart.data(), cart.size(), false, path.string())) vm->vm_run();
        else if (vm->lastError().empty()) { fail("Invalid cartridge"); return false; }
        if (!vm->lastError().empty()) { fail(vm->lastError().c_str()); return false; }
        return true;
    }
    void switchCart() {
        const auto &name = vm->requestedCart();
        if (name == "__FAKE08-DEFAULT.p8" || name == "__FAKE08-SETTINGS.p8") {
            fail("Cartridge stopped");
            return;
        }
        if (name != path.string()) {
            fs::path next(name);
            if (next.is_absolute() || next.has_parent_path()) {
                fail("Only sibling cartridges can be loaded"); return;
            }
            next = path.parent_path() / next;
            std::ifstream file(next, std::ios::binary);
            if (!file) { fail("Cannot open requested cartridge"); return; }
            cart.assign(std::istreambuf_iterator<char>(file), {});
            path = next;
        }
        start();
    }
};

fs::path dataPath(const char *dir) {
    if (dir && *dir) return dir;
    if (auto p = std::getenv("XDG_DATA_HOME"); p && *p) return fs::path(p) / "cartty/pico8";
#ifdef _WIN32
    if (auto p = std::getenv("LOCALAPPDATA"); p && *p) return fs::path(p) / "cartty/pico8";
#endif
    if (auto p = std::getenv("HOME"); p && *p) return fs::path(p) / ".local/share/cartty/pico8";
    throw std::runtime_error("No data directory");
}
constexpr Color palette[] = {
    {0,0,0,255}, COLOR_01,COLOR_02,COLOR_03,COLOR_04,COLOR_05,COLOR_06,COLOR_07,
    COLOR_08,COLOR_09,COLOR_10,COLOR_11,COLOR_12,COLOR_13,COLOR_14,COLOR_15,
    COLOR_128,COLOR_129,COLOR_130,COLOR_131,COLOR_132,COLOR_133,COLOR_134,COLOR_135,
    COLOR_136,COLOR_137,COLOR_138,COLOR_139,COLOR_140,COLOR_141,COLOR_142,COLOR_143,
};
}

void *cartty_pico_create(const char *data_dir) {
    try {
        auto p = std::make_unique<Player>();
        auto dir = dataPath(data_dir);
        fs::create_directories(dir);
        p->host.dataDir = dir.string();
        return p.release();
    } catch (...) { return nullptr; }
}
void cartty_pico_set_log_sink(void *handle, cartty_log_callback callback, void *context) {
    auto *p = static_cast<Player*>(handle);
    if (!p) return;
    p->log = callback;
    p->logContext = context;
    if (p->vm) {
        p->vm->onPrinth = callback;
        p->vm->printhContext = context;
    }
}
int cartty_pico_load(void *handle, const unsigned char *bytes, size_t size, const char *path) {
    auto *p = static_cast<Player*>(handle);
    if (!p) return 0;
    if (!bytes || !size) { p->fail("Empty cartridge"); return 0; }
    try {
        p->cart.assign(bytes, bytes + size);
        p->path = fs::absolute(path && *path ? path : "cart.p8");
        return p->start();
    } catch (const std::exception &e) { p->fail(e.what()); }
    catch (...) { p->fail("Cannot load cartridge"); }
    return 0;
}
void cartty_pico_step(void *handle, unsigned buttons, int x, int y, unsigned mouse) {
    auto *p = static_cast<Player*>(handle);
    if (!p || !p->vm || p->error[0]) return;
    try {
        auto &in = p->host.latched;
        uint8_t held = (buttons & 63) | ((buttons >> 2) & 64);
        in.KDown |= held & ~in.KHeld;
        in.KHeld = held;
        in.mouseX = std::clamp(x, 0, 127);
        in.mouseY = std::clamp(y, 0, 127);
        in.mouseBtnState = mouse & 7;
        if (!p->vm->Step() || !p->vm->lastError().empty()) {
            p->fail(p->vm->lastError().c_str()); return;
        }
        if (p->vm->hasCartRequest()) {
            p->switchCart();
            if (p->error[0]) return;
        }
        p->cursor = 0;
        p->count = p->half ? 368 : 367;
        p->half = !p->half;
        p->vm->fillMono(p->pcm.data(), p->count);
    } catch (const std::exception &e) { p->fail(e.what()); }
    catch (...) { p->fail("Cartridge execution failed"); }
}
void cartty_pico_rgb(void *handle, unsigned char *out) {
    auto *p = static_cast<Player*>(handle);
    if (!out) return;
    if (!p || !p->vm || p->error[0]) { std::memset(out, 0, 128*128*3); return; }
    const auto *fb = p->vm->GetPicoInteralFb();
    const auto *map = p->vm->GetScreenPaletteMap();
    const int mode = p->vm->getPicoRam()->drawState.drawMode & ~64;
    for (int y = 0; y < 128; ++y) for (int x = 0; x < 128; ++x) {
        int sx = x, sy = y;
        switch (mode) {
        case 1: sx /= 2; break;
        case 2: sy /= 2; break;
        case 3: sx /= 2; sy /= 2; break;
        case 5: sx = std::min(x,127-x); break;
        case 6: sy = std::min(y,127-y); break;
        case 7: sx = std::min(x,127-x); sy = std::min(y,127-y); break;
        case 129: sx = 127-x; break;
        case 130: sy = 127-y; break;
        case 131: case 134: sx = 127-x; sy = 127-y; break;
        case 133: sx = y; sy = 127-x; break;
        case 135: sx = 127-y; sy = x; break;
        }
        auto index = (fb[sy*64 + sx/2] >> (4*(sx&1))) & 15;
        auto color = map[index];
        auto rgb = palette[(color & 15) + ((color & 128) >> 3)];
        *out++ = rgb.Red; *out++ = rgb.Green; *out++ = rgb.Blue;
    }
}
size_t cartty_pico_audio(void *handle, short *out, size_t capacity) {
    auto *p = static_cast<Player*>(handle);
    if (!p || !out) return 0;
    auto n = std::min(capacity, p->count - p->cursor);
    std::copy_n(p->pcm.data() + p->cursor, n, out);
    p->cursor += n;
    return n;
}
const char *cartty_pico_error(void *handle) {
    auto *p = static_cast<Player*>(handle);
    return p ? p->error : "No PICO-8 instance";
}
void cartty_pico_destroy(void *handle) { delete static_cast<Player*>(handle); }
