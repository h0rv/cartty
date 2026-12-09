#pragma once
#include "../log.h"
#ifdef __cplusplus
extern "C" {
#endif

/* UTF-8 save directory. NULL or an empty string disables disk persistence. */
void *cartty_tic_create(const char *data_dir);
void cartty_tic_set_log_sink(void *, cartty_log_callback, void *context);
int cartty_tic_load(void *, const unsigned char *, size_t, const char *path);
/* Bits 0..8: left, right, up, down, A, B, X, Y, Return. Mouse: L/R/M. */
void cartty_tic_step(void *, unsigned buttons, int x, int y, unsigned mouse);
/* out must hold 240 * 136 * 3 bytes. */
void cartty_tic_rgb(void *, unsigned char *out);
/* Capacity and result count individual interleaved stereo i16 samples. */
size_t cartty_tic_audio(void *, short *out, size_t capacity);
/* Empty string on success. Errors and exit persist until the next load. */
const char *cartty_tic_error(void *);
int cartty_tic_exited(void *);
void cartty_tic_destroy(void *);
#ifdef __cplusplus
}
#endif
