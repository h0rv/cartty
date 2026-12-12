#define MA_NO_ENGINE
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_GENERATION
#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_NULL /* The Zig null sink needs neither a thread nor a device. */
#define MA_USE_STDINT
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"
#include <stdlib.h>

extern void cartty_audio_render(void *state, int16_t *out, uint32_t frames);

static void render(ma_device *device, void *out, const void *in, ma_uint32 frames) {
    (void)in;
    cartty_audio_render(device->pUserData, out, frames);
}

static ma_device *init_device(uint32_t rate, uint8_t channels, void *state) {
    ma_device_config cfg = ma_device_config_init(ma_device_type_playback);
    cfg.playback.format = ma_format_s16;
    cfg.playback.channels = channels;
    cfg.sampleRate = rate;
    cfg.dataCallback = render;
    cfg.pUserData = state;
    ma_device *device = malloc(sizeof(*device));
    if (!device) return NULL;
    if (ma_device_init(NULL, &cfg, device) != MA_SUCCESS) {
        free(device);
        return NULL;
    }
    return device;
}

void cartty_audio_close(ma_device *device) {
    ma_device_uninit(device);
    free(device);
}

int cartty_audio_probe(uint32_t rate, uint8_t channels) {
    /* A device starts stopped. Never start playback or invoke the callback. */
    ma_device *device = init_device(rate, channels, NULL);
    if (!device) return 0;
    cartty_audio_close(device);
    return 1;
}

ma_device *cartty_audio_open(uint32_t rate, uint8_t channels, void *state) {
    ma_device *device = init_device(rate, channels, state);
    if (!device) return NULL;
    if (ma_device_start(device) != MA_SUCCESS) {
        cartty_audio_close(device);
        return NULL;
    }
    return device;
}

int cartty_audio_stop(ma_device *device) { return ma_device_stop(device) == MA_SUCCESS; }
int cartty_audio_start(ma_device *device) { return ma_device_start(device) == MA_SUCCESS; }
