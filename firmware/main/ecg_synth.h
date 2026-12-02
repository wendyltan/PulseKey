#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "board_config.h"
#include "protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

#define ECG_SCOPE_W     UI_SCOPE_W
#define ECG_SCOPE_H     UI_SCOPE_H
#define ECG_ERASE_W     10

typedef struct {
    uint8_t *trail;
    int height;
    float phase;            // 0..1 cardiac cycle phase
    float sweep_x;          // Visible horizontal beam cursor
    int prev_px;
    int prev_y_q8;
    bool has_prev;
    bool decay_frame;
    float r_flash;          // 0..1 decaying R-wave flash for LED & peak bloom
    float smoothed_bpm;
    float smoothed_amp;
    uint32_t local_beat;
    pk_rgb8_t lut_color;
    uint16_t phosphor_lut[2][256];
} ecg_engine_t;

/**
 * @brief Convert 8-bit RGB to native 16-bit RGB565.
 */
static inline uint16_t pk_rgb565(uint8_t r, uint8_t g, uint8_t b)
{
    return (uint16_t)(((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3));
}

/**
 * @brief Blend two RGB565 colors with alpha in 0..255.
 */
uint16_t pk_blend_rgb565(uint16_t bg, uint16_t fg, uint8_t alpha);

/**
 * @brief Pure physiological P-QRS-T cardiac waveform evaluator.
 * @param phase Normalized beat phase in [0.0, 1.0)
 * @param amp   Amplitude multiplier (0.1 .. 1.0)
 * @param state Agent state affecting wave shape (frozen flattens)
 * @return Normalized deflection roughly in [-0.35, +1.05]
 */
float ecg_sample_pqrst(float phase, float amp, pk_agent_state_t state);

/** Evaluate beat morphology, respiration and load noise at the supplied phase. */
float ecg_sample_physiological(float phase, float amp, uint16_t bpm,
                               pk_agent_state_t state, uint32_t beat, uint32_t clock_ms);

/**
 * @brief Initialize ECG phosphor engine with the ice-blue standby palette.
 */
void ecg_engine_init(ecg_engine_t *eng, uint8_t *trail, int height);

/**
 * @brief Rebuild 256-entry phosphor color LUT if primary color changed.
 */
void ecg_engine_set_color(ecg_engine_t *eng, pk_rgb8_t color);

/**
 * @brief Advance ECG phase, sweep beam, phosphor decay, and return current beam coordinates.
 */
void ecg_engine_step(ecg_engine_t *eng,
                     float dt_sec,
                     uint16_t target_bpm,
                     float target_amp,
                     pk_agent_state_t state,
                     pk_rgb8_t color,
                     bool synchronized,
                     uint32_t clock_ms,
                     uint16_t phase_offset,
                     int *out_head_x,
                     int *out_head_y);

/**
 * @brief Composite a scope-width phosphor lane into RGB565 rows of the given stride.
 */
void ecg_engine_composite(const ecg_engine_t *eng,
                          uint16_t *dst,
                          int stride,
                          int head_x);

/** Overlay the beam head after the other lane elements. */
void ecg_engine_draw_head(const ecg_engine_t *eng, uint16_t *dst, int stride, int head_x, int head_y);

#ifdef __cplusplus
}
#endif
