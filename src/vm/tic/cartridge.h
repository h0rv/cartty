#pragma once
#include <stddef.h>
/* On success, bytes is borrowed from input or owned by *allocation. */
int cartty_tic_unpack(const unsigned char **bytes, size_t *length, unsigned char **allocation);
