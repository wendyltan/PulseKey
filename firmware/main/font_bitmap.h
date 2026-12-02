#pragma once

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Draw crisp ASCII string using built-in 5x7 bitmap font scaled by `scale` (1, 2, 3...).
 * Pitch is (5 * scale + gap) horizontally.
 */
void font_draw_text(uint16_t *fb,
                    int fb_w,
                    int fb_h,
                    int x,
                    int y,
                    const char *text,
                    uint16_t color,
                    int scale,
                    int gap);

/**
 * @brief Return pixel width of `text` rendered with `scale` and `gap`.
 */
int font_measure_text(const char *text, int scale, int gap);

/** Draw only whole glyphs within max_width pixels, with an ellipsis when truncated. */
void font_draw_text_fit(uint16_t *fb, int fb_w, int fb_h, int x, int y, const char *text,
                        uint16_t color, int scale, int gap, int max_width);

/** Draw a centered 1-to-3-digit seven-segment number, 35 pixels tall. */
void font_draw_number7(uint16_t *fb, int fb_w, int fb_h, int center_x, int y,
                       unsigned value, uint16_t color);

#ifdef __cplusplus
}
#endif
