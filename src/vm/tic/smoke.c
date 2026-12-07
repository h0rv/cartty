#include "bridge.h"
#include <png.h>
#include <zlib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "line %d: %s\n", __LINE__, #expr); exit(1); } } while (0)
static unsigned char rgb[240 * 136 * 3];
static short pcm[1470];
static size_t raw(unsigned char *cart, const char *code) {
    size_t n = strlen(code);
    cart[0] = 17; /* default palette and waveforms */
    cart[1] = cart[2] = cart[3] = 0;
    cart[4] = 5; cart[5] = n; cart[6] = n >> 8; cart[7] = 0;
    memcpy(cart + 8, code, n);
    return n + 8;
}
static void put_be32(unsigned char *p, unsigned v) {
    p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v;
}
static void test_png(void *vm, const unsigned char *cart, size_t n) {
    unsigned char pixels[32 * 32 * 4] = {0}, zip[2048], png[8192];
    uLongf zip_n = sizeof zip;
    CHECK(compress(zip, &zip_n, cart, n) == Z_OK);
    unsigned header = 1 | ((unsigned)zip_n << 8);
    for (unsigned i = 0; i < 8; ++i) pixels[i] = (header >> (4 * i)) & 15;
    for (unsigned bit = 0; bit < zip_n * 8; ++bit) pixels[8 + bit] = (zip[bit / 8] >> (bit % 8)) & 1;
    png_image img = {.version = PNG_IMAGE_VERSION, .width = 32, .height = 32, .format = PNG_FORMAT_RGBA};
    png_alloc_size_t len = sizeof png;
    CHECK(png_image_write_to_memory(&img, png, &len, 0, pixels, 0, NULL));
    CHECK(cartty_tic_load(vm, png, len, "pixels.tic.png"));
    unsigned char *chunk = png + len - 12; /* insert before IEND */
    memmove(chunk + zip_n + 12, chunk, 12);
    put_be32(chunk, zip_n); memcpy(chunk + 4, "caRt", 4); memcpy(chunk + 8, zip, zip_n);
    put_be32(chunk + 8 + zip_n, crc32(0, chunk + 4, 4 + zip_n));
    CHECK(cartty_tic_load(vm, png, len + zip_n + 12, "chunk.tic.png"));
    cartty_tic_step(vm, 0, 0, 0, 0);
    CHECK(cartty_tic_exited(vm));
}
int main(void) {
    void *vm = cartty_tic_create(NULL);
    CHECK(vm);
    unsigned char cart[2048];
    size_t n = raw(cart,
        "t=0 function TIC() local x,y,l,m,r=mouse() "
        "if t%3==0 then assert(x==239 and y==135 and l and not m and r) "
        "elseif t%3==1 then assert(x==0 and y==0 and not l and m and not r) "
        "else assert(x==12 and y==34 and not l and not m and not r) end "
        "assert(btn(2) and btn(0) and btn(4) and not btn(3)) "
        "assert(time()>=0 and time()<60000) "
        "cls(t%2) pix(239,135,12) sfx(0,30,4,0,15) t=t+1 end");
    CHECK(cartty_tic_load(vm, cart, n, "input.tic"));
    int sound = 0;
    for (int i = 0; i < 60; ++i) {
        switch (i % 3) {
        case 0: cartty_tic_step(vm, 1 | 4 | 16, 1000, 136, 3); break;
        case 1: cartty_tic_step(vm, 1 | 4 | 16, -1, -1, 4); break;
        default: cartty_tic_step(vm, 1 | 4 | 16, 12, 34, 0); break;
        }
        if (*cartty_tic_error(vm)) fprintf(stderr, "%s\n", cartty_tic_error(vm));
        CHECK(!*cartty_tic_error(vm) && !cartty_tic_exited(vm));
        cartty_tic_rgb(vm, rgb);
        CHECK(!memcmp(rgb, i % 2 ? "\x5d\x27\x5d" : "\x1a\x1c\x2c", 3));
        CHECK(!memcmp(rgb + sizeof rgb - 3, "\xf4\xf4\xf4", 3));
        CHECK(cartty_tic_audio(vm, pcm, 17) == 17);
        CHECK(cartty_tic_audio(vm, pcm + 17, 1453) == 1453);
        CHECK(cartty_tic_audio(vm, pcm, 1) == 0);
        for (unsigned j = 0; j < 1470; ++j) sound |= pcm[j] != 0;
    }
    CHECK(sound);
    CHECK(!cartty_tic_load(vm, cart, n - 1, NULL) && *cartty_tic_error(vm));
    n = raw(cart, "function TIC() error('cart failure') end");
    CHECK(cartty_tic_load(vm, cart, n, NULL));
    cartty_tic_step(vm, 0, 0, 0, 0);
    CHECK(strstr(cartty_tic_error(vm), "cart failure") && !cartty_tic_exited(vm));
    n = raw(cart, "this is not Lua");
    CHECK(cartty_tic_load(vm, cart, n, NULL));
    cartty_tic_step(vm, 0, 0, 0, 0);
    CHECK(*cartty_tic_error(vm));
    n = raw(cart, "function TIC() exit() end");
    for (int i = 0; i < 12; ++i) {
        CHECK(cartty_tic_load(vm, cart, n, NULL));
        CHECK(!cartty_tic_exited(vm) && !*cartty_tic_error(vm));
        cartty_tic_step(vm, 0, 0, 0, 0);
        CHECK(cartty_tic_exited(vm) && !*cartty_tic_error(vm));
    }
    test_png(vm, cart, n);
    cartty_tic_destroy(vm);
    return 0;
}
