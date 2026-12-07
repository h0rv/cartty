#include "fake08_bridge.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <vector>
#include <string>

static void check(bool pass, const char *msg) {
    if (!pass) { std::fprintf(stderr, "pico_smoke: %s\n", msg); std::exit(1); }
}
int main(int argc, char **argv) {
    namespace fs = std::filesystem;
    auto dir = fs::temp_directory_path() / ("cartty-pico-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    auto p = cartty_pico_create(dir.string().c_str());
    check(p, "create");
    auto load = [&](std::string code) {
        auto cart = "pico-8 cartridge // http://www.pico-8.com\nversion 42\n__lua__\n" + code + "\n";
        return cartty_pico_load(p, (const unsigned char*)cart.data(), cart.size(), "smoke.p8");
    };
    check(!load("function !"), "syntax error must fail during load");
    check(*cartty_pico_error(p), "missing diagnostic");
    const char *code = R"(function _init()
 cartdata('cartty_smoke')
 dset(0,dget(0)+1)
 poke(0x5f2d,1)
 poke(0x5f2c,5)
 poke(0x5f18,136)
 poke(0x3200,24) poke(0x3201,14) poke(0x3241,16)
 sfx(0)
end
function _update60()
 cls(0)
 if btn(1) and btn(4) and stat(34)==1 then pset(stat(32),stat(33),8) end
 pset(0,0,dget(0))
end)";
    for (int cycle = 0; cycle < 2; ++cycle) {
        check(load(code), cartty_pico_error(p));
        size_t samples = 0;
        bool sound = false;
        for (int i = 0; i < 60; ++i) {
            cartty_pico_step(p, i%2 ? 0 : 18, 11, 9, 1);
            check(!*cartty_pico_error(p), cartty_pico_error(p));
            std::array<unsigned char, 128*128*3> rgb{};
            cartty_pico_rgb(p, rgb.data());
            const auto *pixel = rgb.data() + 3*(9*128+116);
            check(pixel[0] == (i%2 ? 0 : 190) && pixel[1] == (i%2 ? 0 : 18), "mirrored pixel, input or extended palette");
            check(rgb[0] == (cycle ? 126 : 29), "cartdata not restored");
            std::array<short,400> pcm{};
            check(cartty_pico_audio(p,pcm.data(),10) == 10, "partial audio read");
            size_t n = 10 + cartty_pico_audio(p,pcm.data()+10,390);
            check(n == 367u + i%2, "fractional sample rate");
            check(cartty_pico_audio(p,pcm.data(),400) == 0, "frame read twice");
            sound |= std::any_of(pcm.begin(),pcm.begin()+n,[](short s){return s != 0;});
            samples += n;
        }
        check(sound && samples == 22050, "audio generation");
    }
    check(load("poke(0x5f2d,1) t=0 function _update60() "
               "local x,y,b=stat(32),stat(33),stat(34) "
               "if t==0 then assert(x==12 and y==34 and b==0) "
               "elseif t==1 then assert(x==0 and y==127 and b==6) "
               "else assert(x==127 and y==0 and b==0) end t+=1 end"), "load devkit cart");
    cartty_pico_step(p,0,12,34,0);
    cartty_pico_step(p,0,-1,128,6);
    cartty_pico_step(p,0,128,-1,0);
    check(!*cartty_pico_error(p), cartty_pico_error(p));
    check(load("function _update60() missing_function() end"), "load runtime error cart");
    cartty_pico_step(p,0,0,0,0);
    check(*cartty_pico_error(p), "no runtime diagnostic");
    check(load("cls(2)"), "reload static cart");
    for(int i=0;i<3;++i) cartty_pico_step(p,0,0,0,0);
    check(!*cartty_pico_error(p), "static cart reported as failed");
    for (int i = 1; i < argc; ++i) {
        std::ifstream file(argv[i], std::ios::binary);
        std::vector<unsigned char> png{std::istreambuf_iterator<char>(file), {}};
        check(cartty_pico_load(p,png.data(),png.size(),argv[i]), cartty_pico_error(p));
        cartty_pico_step(p,0,0,0,0);
        check(!*cartty_pico_error(p), cartty_pico_error(p));
    }
    cartty_pico_destroy(p);
    fs::remove_all(dir);
}
