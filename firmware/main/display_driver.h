#pragma once

#include <stdint.h>
#include <stdbool.h>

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

/**
 * @brief Swap front/back framebuffers and DMA-flush dirty row range [y_start, y_end) to ST7789.
 * Waits safely for any prior SPI DMA transfer before reusing DMA strip buffers.
 */
void display_present_rows(int y_start, int y_end);

#ifdef __cplusplus
}
#endif
