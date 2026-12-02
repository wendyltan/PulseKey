#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*cdc_line_cb_t)(const char *line, size_t len, void *ctx);

void cdc_transport_init(void);
bool cdc_transport_is_connected(void);
void cdc_transport_send(const char *data, size_t len);
void cdc_transport_poll_lines(cdc_line_cb_t cb, void *ctx, uint32_t wait_ms);

#ifdef __cplusplus
}
#endif
