#pragma once
#include <stddef.h>

/* One cartridge printh/trace call, without an added newline. Bytes are
   borrowed only during the call. Do not re-enter a VM from the callback.
   Pass NULL as the callback to detach. Errors use the bridge's error API. */
typedef void (*cartty_log_callback)(void *context, const char *bytes, size_t len);
