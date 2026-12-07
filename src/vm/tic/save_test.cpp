#include "bridge.h"
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace fs = std::filesystem;
#define CHECK(expr) do { if (!(expr)) throw std::runtime_error(#expr); } while (0)
using VM = std::unique_ptr<void, decltype(&cartty_tic_destroy)>;

static void load(const VM &vm, const std::string &code, const char *path) {
    std::vector<unsigned char> cart{5, (unsigned char)code.size(), (unsigned char)(code.size() >> 8), 0};
    cart.insert(cart.end(), code.begin(), code.end());
    CHECK(cartty_tic_load(vm.get(), cart.data(), cart.size(), path));
}
static void step(const VM &vm, unsigned buttons = 0) {
    cartty_tic_step(vm.get(), buttons, 0, 0, 0);
    if (*cartty_tic_error(vm.get())) throw std::runtime_error(cartty_tic_error(vm.get()));
}

static void run(const fs::path &root) {
    auto dir = root / fs::u8path(u8"donn\u00e9es");
    auto create = [&]() {
        VM vm(cartty_tic_create(dir.u8string().c_str()), cartty_tic_destroy);
        CHECK(vm);
        return vm;
    };
    const std::string tag = "-- saveid: ../escaped\n";
    auto vm = create();
    load(vm, tag + "function TIC() pmem(255, 1234567) end", "one.tic");
    step(vm);
    auto save = dir / "d7c20adc401e010e38b74f4ba2c15985"; // MD5 of the parsed saveid
    CHECK(fs::file_size(save) == 1024 && !fs::exists(root / "escaped"));
    fs::last_write_time(save, fs::last_write_time(save) - std::chrono::hours(24));
    auto stamp = fs::last_write_time(save);
    step(vm);
    load(vm, tag + "assert(pmem(255)==1234567) function TIC() end", "two.tic");
    step(vm);
    vm.reset();
    CHECK(fs::last_write_time(save) == stamp);

    const std::string source = "function TIC() if btn(4) then pmem(0,77) else assert(pmem(0)==77) end end";
    vm = create();
    load(vm, source, "original.tic");
    step(vm, 16);
    vm = create();
    load(vm, source, "renamed.tic");
    step(vm);
    load(vm, "assert(pmem(0)==0 and pmem(255)==0) function TIC() end", "renamed.tic");
    step(vm);

    // Force the tick write to fail; both close paths must retry the dirty image.
    for (bool destroy : {false, true}) {
        int value = destroy ? 2 : 1;
        load(vm, tag + "function TIC() pmem(0," + std::to_string(value) + ") end", nullptr);
        auto backup = root / "backup";
        fs::rename(dir, backup);
        std::ofstream(dir).put('x');
        cartty_tic_step(vm.get(), 0, 0, 0, 0);
        CHECK(*cartty_tic_error(vm.get()));
        fs::remove(dir);
        fs::rename(backup, dir);
        if (destroy) vm = create();
        load(vm, tag + "assert(pmem(0)==" + std::to_string(value) + " and pmem(255)==1234567) function TIC() end", nullptr);
        step(vm);
    }
}

int main() try {
    auto dir = fs::temp_directory_path() / ("cartty-tic-save-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    CHECK(fs::create_directory(dir));
    try { run(dir); } catch (...) { fs::remove_all(dir); throw; }
    fs::remove_all(dir);
    return 0;
} catch (const std::exception &e) { std::fprintf(stderr, "%s\n", e.what()); return 1; }
