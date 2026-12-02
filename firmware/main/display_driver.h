#pragma once

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Initialize ST7789 320x172 SPI+DMA display, LEDC PWM backlight, and double framebuffers.
 */
bool display_driver_init(void);

/**
 * @brief Set backlight brightness (10..100%).
 */
void display_set_brightness(uint8_t percent);

/**
 * @brief Acquire current back framebuffer (320x172 native RGB565).
 */
uint16_t *display_get_back_buffer(void);

typedef struct {
    int x, y, w, h;
} display_region_t;

/**
 * @brief Swap framebuffers once and DMA-flush the dirty rectangles to ST7789.
 * Waits safely for any prior SPI DMA transfer before reusing DMA strip buffers.
 */
void display_present(const display_region_t *regions, size_t count);

#ifdef __cplusplus
}
#endif
