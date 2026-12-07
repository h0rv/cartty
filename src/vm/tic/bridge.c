#include "bridge.h"
#include "cartridge.h"
#include "api.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <time.h>
#endif

typedef struct {
    tic80 *tic;
    size_t cursor, available;
    u64 epoch;
    int loaded, frame, exited;
    char error[1024];
} Backend;

/* The upstream callbacks carry no context. All VM operations are synchronous
   on the player's main thread; set the owner only while inside the VM. */
static _Thread_local Backend *owner;
static void on_error(const char *message) {
    if (owner && !owner->error[0])
        snprintf(owner->error, sizeof(owner->error), "%s", message && *message ? message : "TIC-80 script error");
}
static void on_cart_exit(void) { if (owner) owner->exited = 1; }

static u64 clock_ticks(void) {
#ifdef _WIN32
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return (u64)t.QuadPart;
#else
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (u64)t.tv_sec * 1000000000u + (u64)t.tv_nsec;
#endif
}
static u64 counter(void *unused) { (void)unused; return clock_ticks() - owner->epoch; }
static u64 frequency(void *unused) {
    (void)unused;
#ifdef _WIN32
    LARGE_INTEGER hz;
    QueryPerformanceFrequency(&hz);
    return (u64)hz.QuadPart;
#else
    return 1000000000u;
#endif
}

static void close_vm(Backend *b) {
    if (!b->tic) return;
    owner = b;
    tic80_delete(b->tic);
    owner = NULL;
    b->tic = NULL;
}
void *cartty_tic_create(const char *data_dir) {
    (void)data_dir;
    return calloc(1, sizeof(Backend));
}
int cartty_tic_load(void *handle, const unsigned char *bytes, size_t n, const char *path) {
    (void)path;
    Backend *b = handle;
    if (!b) return 0;
    close_vm(b);
    *b = (Backend){0};
    unsigned char *allocation = NULL;
    if (!cartty_tic_unpack(&bytes, &n, &allocation)) {
        strcpy(b->error, "Invalid or empty TIC-80 cartridge");
        free(allocation);
        return 0;
    }
    b->tic = tic80_create(TIC80_SAMPLERATE, TIC80_PIXEL_COLOR_RGBA8888);
    if (!b->tic) {
        free(allocation);
        strcpy(b->error, "Unable to create TIC-80 VM");
        return 0;
    }
    b->tic->callback.error = on_error;
    b->tic->callback.exit = on_cart_exit;
    owner = b;
    tic80_load(b->tic, (void *)bytes, (s32)n);
    owner = NULL;
    free(allocation);
    if (!((tic_mem *)b->tic)->cart.code.data[0]) strcpy(b->error, "TIC-80 cartridge has no code");
    b->loaded = !b->error[0];
    b->epoch = clock_ticks();
    return b->loaded;
}
static int clamp_coord(int v, int limit) { return v < 0 ? 0 : v >= limit ? limit - 1 : v; }
void cartty_tic_step(void *handle, unsigned buttons, int x, int y, unsigned mouse) {
    Backend *b = handle;
    if (!b || !b->loaded || b->error[0] || b->exited) return;
    tic80_input in = {0};
    in.gamepads.first.data = ((buttons & 3) << 2) | ((buttons >> 2) & 3) | (buttons & 0xf0);
    if (buttons & 256) in.keyboard.keys[0] = tic_key_return;
    in.mouse.x = clamp_coord(x, TIC80_WIDTH) + TIC80_MARGIN_LEFT;
    in.mouse.y = clamp_coord(y, TIC80_HEIGHT) + TIC80_MARGIN_TOP;
    in.mouse.left = !!(mouse & 1);
    in.mouse.right = !!(mouse & 2);
    in.mouse.middle = !!(mouse & 4);
    owner = b;
    tic80_tick(b->tic, in, counter, frequency);
    tic80_sound(b->tic);
    owner = NULL;
    b->frame = 1;
    b->cursor = 0;
    b->available = b->tic->samples.count;
}
void cartty_tic_rgb(void *handle, unsigned char *out) {
    Backend *b = handle;
    if (!out) return;
    if (!b || !b->frame) { memset(out, 0, TIC80_WIDTH * TIC80_HEIGHT * 3); return; }
    for (int y = 0; y < TIC80_HEIGHT; ++y) {
        const unsigned char *p = (const unsigned char *)(b->tic->screen +
            (y + TIC80_MARGIN_TOP) * TIC80_FULLWIDTH + TIC80_MARGIN_LEFT);
        for (int x = 0; x < TIC80_WIDTH; ++x, p += 4, out += 3) memcpy(out, p, 3);
    }
}
size_t cartty_tic_audio(void *handle, short *out, size_t capacity) {
    Backend *b = handle;
    if (!b || !out || !b->available || !capacity) return 0;
    size_t n = capacity < b->available ? capacity : b->available;
    memcpy(out, b->tic->samples.buffer + b->cursor, n * sizeof(*out));
    b->cursor += n;
    b->available -= n;
    return n;
}
const char *cartty_tic_error(void *handle) { return handle ? ((Backend *)handle)->error : "Missing TIC-80 backend"; }
int cartty_tic_exited(void *handle) { return handle && ((Backend *)handle)->exited; }
void cartty_tic_destroy(void *handle) {
    if (handle) { close_vm(handle); free(handle); }
}
