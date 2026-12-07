#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/* name is a host-generated hex digest, never a cartridge-supplied path. */
int cartty_pmem_read(const char *dir, const char *name, void *data, size_t size);
int cartty_pmem_write(const char *dir, const char *name, const void *data, size_t size);
#ifdef __cplusplus
}
#endif
