#pragma once
#include "../log.h"
#ifdef __cplusplus
extern "C" {
#endif
/* All calls belong on the VM thread. A null data_dir uses the XDG default. */
void *cartty_pico_create(const char *data_dir);
void cartty_pico_set_log_sink(void *, cartty_log_callback, void *context);
int cartty_pico_load(void *, const unsigned char *, size_t, const char *path);
void cartty_pico_step(void *, unsigned buttons, int x, int y, unsigned mouse);
/* Supply 128 * 128 * 3 bytes in top to bottom RGB order. */
void cartty_pico_rgb(void *, unsigned char *);
/* Read this frame's mono 22050 Hz PCM. Capacity and result are in samples. */
size_t cartty_pico_audio(void *, short *, size_t);
/* Empty on success. Borrowed until the next load, step or destroy. */
const char *cartty_pico_error(void *);
void cartty_pico_destroy(void *);
#ifdef __cplusplus
}
#endif
