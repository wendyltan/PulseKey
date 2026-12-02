#include "ecg_synth.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

static float fast_gauss(float x, float mu, float sigma)
{
    float d = (x - mu) / sigma;
    return expf(-0.5f * d * d);
}

uint16_t pk_blend_rgb565(uint16_t bg, uint16_t fg, uint8_t alpha)
{
    if (alpha == 0) return bg;
    if (alpha == 255) return fg;
    uint32_t inv = 255 - alpha;

    uint32_t bg_r = (bg >> 11) & 0x1F;
    uint32_t bg_g = (bg >> 5) & 0x3F;
    uint32_t bg_b = bg & 0x1F;

    uint32_t fg_r = (fg >> 11) & 0x1F;
    uint32_t fg_g = (fg >> 5) & 0x3F;
    uint32_t fg_b = fg & 0x1F;

    uint32_t r = (bg_r * inv + fg_r * alpha + 127) / 255;
    uint32_t g = (bg_g * inv + fg_g * alpha + 127) / 255;
    uint32_t b = (bg_b * inv + fg_b * alpha + 127) / 255;

    return (uint16_t)((r << 11) | (g << 5) | b);
}

float ecg_sample_pqrst(float phase, float amp, pk_agent_state_t state)
{
    phase = phase - floorf(phase);
    if (amp < 0.05f) amp = 0.05f;
    if (amp > 1.0f) amp = 1.0f;

    if (state == PK_STATE_FROZEN) {
        // Suspended minimal baseline heartbeat
        amp *= 0.14f;
    }

    float p = 0.13f * fast_gauss(phase, 0.150f, 0.030f);
    float q = -0.15f * fast_gauss(phase, 0.262f, 0.010f);
    float r = 1.00f * fast_gauss(phase, 0.295f, 0.011f);
    float s = -0.29f * fast_gauss(phase, 0.326f, 0.012f);
    float t = 0.27f * fast_gauss(phase, 0.535f, 0.048f);

    float val = (p + q + r + s + t) * amp;

    if (state == PK_STATE_ERROR) {
        // Subtle high-frequency alert ripple on isoelectric segments
        val += 0.045f * sinf(phase * 62.8318f);
    }

    return val;
}

static void build_lut(ecg_engine_t *eng, pk_rgb8_t color)
{
    const uint8_t bg_r = 5, bg_g = 9, bg_b = 13;
    eng->grid_bg = pk_rgb565(bg_r, bg_g, bg_b);
    eng->grid_minor = pk_rgb565(11, 24, 34);
    eng->grid_major = pk_rgb565(18, 40, 54);

    for (int i = 0; i < 256; i++) {
        float t;
        uint8_t r, g, b;
        if (i <= 185) {
            // Non-linear phosphor persistence ramp from dark bg to primary color
            float norm = (float)i / 185.0f;
            t = powf(norm, 1.35f);
            r = (uint8_t)(bg_r + (color.r - bg_r) * t);
            g = (uint8_t)(bg_g + (color.g - bg_g) * t);
            b = (uint8_t)(bg_b + (color.b - bg_b) * t);
        } else {
            // Hot phosphor bloom toward pure white core
            float norm = (float)(i - 185) / 70.0f;
            t = norm * norm;
            r = (uint8_t)(color.r + (255 - color.r) * t);
            g = (uint8_t)(color.g + (255 - color.g) * t);
            b = (uint8_t)(color.b + (255 - color.b) * t);
        }
        eng->phosphor_lut[i] = pk_rgb565(r, g, b);
    }
    eng->lut_color = color;
}

void ecg_engine_set_color(ecg_engine_t *eng, pk_rgb8_t color)
{
    if (!eng) return;
    if (eng->lut_color.r == color.r &&
        eng->lut_color.g == color.g &&
        eng->lut_color.b == color.b) {
        return;
    }
    build_lut(eng, color);
}

void ecg_engine_init(ecg_engine_t *eng, uint8_t *trail, int height)
{
    memset(eng, 0, sizeof(*eng));
    eng->trail = trail;
    eng->height = height;
    memset(trail, 0, (size_t)ECG_SCOPE_W * height);
    eng->smoothed_bpm = 62.0f;
    eng->smoothed_amp = 0.65f;
    eng->lut_color = (pk_rgb8_t){0, 0, 0};
    pk_rgb8_t ice_blue = {0x38, 0xBD, 0xF8};
    build_lut(eng, ice_blue);
}

static inline void plot_glow(ecg_engine_t *eng, int x, int y, uint8_t val)
{
    if (x < 0 || x >= ECG_SCOPE_W || y < 0 || y >= eng->height) return;
    int idx = y * ECG_SCOPE_W + x;
    if (val > eng->trail[idx]) {
        eng->trail[idx] = val;
    }
}

static void draw_trace_segment(ecg_engine_t *eng, int x0, int y0, int x1, int y1)
{
    int dx = x1 - x0;
    int dy = y1 - y0;
    int steps = abs(dx);
    if (abs(dy) > steps) steps = abs(dy);
    if (steps == 0) steps = 1;

    for (int s = 0; s <= steps; s++) {
        int x = x0 + (dx * s) / steps;
        int y = y0 + (dy * s) / steps;
        // Wrap horizontally on scope
        x = ((x % ECG_SCOPE_W) + ECG_SCOPE_W) % ECG_SCOPE_W;
        plot_glow(eng, x, y, 255);
        plot_glow(eng, x, y - 1, 175);
        plot_glow(eng, x, y + 1, 175);
        plot_glow(eng, x, y - 2, 82);
        plot_glow(eng, x, y + 2, 82);
    }
}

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
                     int *out_head_y)
{
    if (!eng) return;
    if (dt_sec <= 0.0f || dt_sec > 0.1f) dt_sec = 1.0f / 60.0f;

    ecg_engine_set_color(eng, color);

    // 1. Decay existing phosphor trail smoothly (~2.6s persistence)
    // Subtract at least 1 so low values fully reach 0 cleanly.
    const size_t total_px = (size_t)ECG_SCOPE_W * eng->height;
    for (size_t i = 0; i < total_px; i++) {
        uint8_t v = eng->trail[i];
        if (v > 0) {
            uint8_t decayed = (uint8_t)((v * 248U) >> 8);
            if (decayed == v) decayed--;
            eng->trail[i] = decayed;
        }
    }

    // 2. Use the shared host clock when available. Legacy hosts and standby have a local oscillator.
    const float r_peak_phase = 0.295f;
    const float peak_brightness = (state == PK_STATE_FROZEN) ? 0.25f : 1.0f;
    const unsigned sweep_speed = (state == PK_STATE_FROZEN) ? 45U : 96U;
    int old_x = (int)eng->sweep_x;
    if (synchronized) {
        if (eng->smoothed_bpm != target_bpm) eng->has_prev = false;
        eng->smoothed_bpm = target_bpm;
        eng->smoothed_amp = target_amp;
        uint32_t beat_ms = (clock_ms % 60000U * target_bpm + phase_offset) % 60000U;
        eng->phase = (float)beat_ms / 60000.0f;
        float since_peak = eng->phase - r_peak_phase;
        if (since_peak < 0) since_peak += 1.0f;
        eng->r_flash = peak_brightness * expf(-7.2f * since_peak * 60.0f / target_bpm);
        eng->sweep_x = (float)((clock_ms * sweep_speed) % (ECG_SCOPE_W * 1000U)) / 1000.0f;
    } else {
        float alpha = 1.0f - expf(-dt_sec * 6.0f);
        eng->smoothed_bpm += ((float)target_bpm - eng->smoothed_bpm) * alpha;
        eng->smoothed_amp += (target_amp - eng->smoothed_amp) * alpha;
        float prev_phase = eng->phase;
        eng->phase += eng->smoothed_bpm / 60.0f * dt_sec;
        bool wrapped = eng->phase >= 1.0f;
        if (wrapped) eng->phase -= 1.0f;
        bool crossed_peak = wrapped ? prev_phase < r_peak_phase || eng->phase >= r_peak_phase
                                   : prev_phase < r_peak_phase && eng->phase >= r_peak_phase;
        eng->r_flash = crossed_peak ? peak_brightness : eng->r_flash * expf(-dt_sec * 7.2f);
        eng->sweep_x += sweep_speed * dt_sec;
        if (eng->sweep_x >= ECG_SCOPE_W) eng->sweep_x -= ECG_SCOPE_W;
    }
    if (eng->r_flash < 0.005f) eng->r_flash = 0.0f;

    int curr_x = (int)eng->sweep_x;
    if (curr_x < 0) curr_x = 0;
    if (curr_x >= ECG_SCOPE_W) curr_x = ECG_SCOPE_W - 1;

    // 4. Clear a clean 10px blanking gap ahead of the moving beam
    int delta_x = curr_x - old_x;
    if (delta_x < 0) delta_x += ECG_SCOPE_W;
    if (delta_x > 24) delta_x = 0; // A clock correction must not erase a whole sweep.
    for (int step = 1; step <= delta_x + 10; step++) {
        int gx = (old_x + step) % ECG_SCOPE_W;
        for (int y = 0; y < eng->height; y++) {
            eng->trail[y * ECG_SCOPE_W + gx] = 0;
        }
    }

    // 5. Scale each trace to its own lane's baseline and clip its phosphor to that lane.
    float sample = ecg_sample_pqrst(eng->phase, eng->smoothed_amp, state);
    int baseline_y = eng->height * 68 / ECG_SCOPE_H;
    int curr_y = baseline_y - (int)lroundf(sample * eng->height * 56.0f / ECG_SCOPE_H);
    if (curr_y < 4) curr_y = 4;
    if (curr_y > eng->height - 5) curr_y = eng->height - 5;

    if (eng->has_prev) {
        int unwrapped_x = (curr_x < eng->prev_px) ? (curr_x + ECG_SCOPE_W) : curr_x;
        if (unwrapped_x - eng->prev_px <= 24) {
            draw_trace_segment(eng, eng->prev_px, eng->prev_py, unwrapped_x, curr_y);
        } else {
            draw_trace_segment(eng, curr_x, curr_y, curr_x, curr_y);
        }
    } else {
        draw_trace_segment(eng, curr_x, curr_y, curr_x, curr_y);
        eng->has_prev = true;
    }

    eng->prev_px = curr_x;
    eng->prev_py = curr_y;

    if (out_head_x) *out_head_x = curr_x;
    if (out_head_y) *out_head_y = curr_y;
}

void ecg_engine_composite(const ecg_engine_t *eng,
                          uint16_t *dst,
                          int head_x,
                          int head_y,
                          pk_rgb8_t color,
                          bool show_grid)
{
    if (!eng || !dst) return;

    const uint16_t *lut = eng->phosphor_lut;
    const uint16_t bg = eng->grid_bg;
    const uint16_t minor_c = eng->grid_minor;
    const uint16_t major_c = eng->grid_major;

    for (int y = 0; y < eng->height; y++) {
        bool y_major = y == eng->height * 68 / ECG_SCOPE_H || (show_grid && y % 32 == 0);
        bool y_minor = show_grid && y % 8 == 0;
        const uint8_t *row_trail = &eng->trail[y * ECG_SCOPE_W];
        uint16_t *row_dst = &dst[y * ECG_SCOPE_W];

        for (int x = 0; x < ECG_SCOPE_W; x++) {
            uint8_t t = row_trail[x];
            if (t >= 20) {
                row_dst[x] = lut[t];
            } else {
                bool x_major = show_grid && x % 32 == 0;
                bool x_minor = show_grid && x % 8 == 0;
                uint16_t base_px = bg;
                if (x_major || y_major) {
                    base_px = major_c;
                } else if (x_minor || y_minor) {
                    base_px = minor_c;
                }
                row_dst[x] = (t > 0) ? pk_blend_rgb565(base_px, lut[t], (uint8_t)(t * 8)) : base_px;
            }
        }
    }

    // Render bright leading phosphor cursor dot + soft colored aura
    uint16_t corona = pk_rgb565(color.r, color.g, color.b);
    uint16_t hot_core = pk_rgb565(255, 255, 255);
    for (int dy = -2; dy <= 2; dy++) {
        int py = head_y + dy;
        if (py < 0 || py >= eng->height) continue;
        for (int dx = -2; dx <= 2; dx++) {
            int px = head_x + dx;
            if (px < 0 || px >= ECG_SCOPE_W) continue;
            int d2 = dx * dx + dy * dy;
            if (d2 <= 1) {
                dst[py * ECG_SCOPE_W + px] = hot_core;
            } else if (d2 <= 4) {
                dst[py * ECG_SCOPE_W + px] = pk_blend_rgb565(corona, hot_core, 128);
            }
        }
    }
}
