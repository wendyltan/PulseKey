#include "ecg_synth.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { PHOSPHOR_NEON = 192, PHOSPHOR_HALO = 90, TRACE_CORE = 210, SUBPIXEL = 256 };
static const float r_peak_phase = 0.295f;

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

static float sample_pqrst(float phase, float amp, pk_agent_state_t state, float variation)
{
    phase = phase - floorf(phase);
    if (amp < 0.05f) amp = 0.05f;
    if (amp > 1.0f) amp = 1.0f;

    if (state == PK_STATE_FROZEN) {
        // Suspended minimal baseline heartbeat
        amp *= 0.14f;
    }

    float p = 0.13f * fast_gauss(phase, 0.150f + 0.004f * variation, 0.030f);
    float q = -0.15f * fast_gauss(phase, 0.262f, 0.010f);
    float r = fast_gauss(phase, r_peak_phase, 0.011f);
    float s = -0.29f * fast_gauss(phase, 0.326f, 0.012f);
    float t = 0.27f * fast_gauss(phase, 0.535f + 0.008f * variation, 0.048f);
    return (p + q + r + s + t) * amp * (1.0f + 0.035f * variation);
}

float ecg_sample_pqrst(float phase, float amp, pk_agent_state_t state)
{
    return sample_pqrst(phase, amp, state, 0.0f);
}

static float signed_noise(uint32_t seed)
{
    seed = (seed ^ (seed >> 16)) * 0x7FEB352DU;
    seed = (seed ^ (seed >> 15)) * 0x846CA68BU;
    seed ^= seed >> 16;
    return (float)(seed & 0xFFFFU) * (2.0f / 65535.0f) - 1.0f;
}

float ecg_sample_physiological(float phase, float amp, uint16_t bpm,
                               pk_agent_state_t state, uint32_t beat, uint32_t clock_ms)
{
    // Eight seconds per breath divides the host clock period, so its reset is seamless.
    float drift = 0.028f * sinf((float)(clock_ms % 8000U) * (6.2831853f / 8000.0f));
    float noise = 0.0f;
    if (bpm >= 110 || state == PK_STATE_ERROR) {
        float burst = (float)(clock_ms % 20U) / 20.0f;
        noise = 0.056f * burst * (1.0f - burst) * signed_noise(clock_ms / 20U + 0xC7U);
    }
    return sample_pqrst(phase, amp, state, signed_noise(beat + 1U)) + drift + noise;
}

static void build_lut(ecg_engine_t *eng, pk_rgb8_t color)
{
    for (int i = 0; i < 256; i++) {
        uint8_t r, g, b;
        if (i <= PHOSPHOR_NEON) {
            float level = (float)i / PHOSPHOR_NEON;
            float t = level * (0.5f + 0.5f * level);
            r = (uint8_t)(color.r * t);
            g = (uint8_t)(color.g * t);
            b = (uint8_t)(color.b * t);
        } else {
            // The fresh core stays white-hot while the edges retain the lane hue.
            float remaining = (float)(255 - i) / (255 - PHOSPHOR_NEON);
            float t = 1.0f - remaining * remaining;
            r = (uint8_t)(color.r + (255 - color.r) * t);
            g = (uint8_t)(color.g + (255 - color.g) * t);
            b = (uint8_t)(color.b + (255 - color.b) * t);
        }
        eng->phosphor_lut[0][i] = pk_rgb565(r, g, b);
        eng->phosphor_lut[1][i] = pk_rgb565((r * 9 + 5) / 10, (g * 9 + 5) / 10, (b * 9 + 5) / 10);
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
    eng->smoothed_bpm = STANDBY_BPM;
    eng->smoothed_amp = 0.65f;
    eng->lut_color = (pk_rgb8_t){0, 0, 0};
    pk_rgb8_t ice_blue = {0x38, 0xBD, 0xF8};
    build_lut(eng, ice_blue);
}

static inline void plot_glow(ecg_engine_t *eng, int x, int y, uint8_t val)
{
    if (x >= ECG_SCOPE_W) x -= ECG_SCOPE_W;
    if (x < 0 || y < 0 || y >= eng->height) return;
    int idx = y * ECG_SCOPE_W + x;
    if (val > eng->trail[idx]) {
        eng->trail[idx] = val;
    }
}

static void draw_trace_segment(ecg_engine_t *eng, int x0, int y0_q8, int x1, int y1_q8)
{
    int dx = x1 - x0;
    int dy_q8 = y1_q8 - y0_q8;
    if (abs(dy_q8) <= (dx > 0 ? dx : 1) * SUBPIXEL) {
        int slope = dx > 0 ? dy_q8 / dx : 0;
        for (int x = x0; x <= x1; x++) {
            int y_q8 = x == x1 ? y1_q8 : y0_q8 + (x - x0) * slope;
            int y = y_q8 / SUBPIXEL;
            int coverage = y_q8 % SUBPIXEL;
            plot_glow(eng, x, y - 1, PHOSPHOR_HALO * (SUBPIXEL - coverage) / SUBPIXEL);
            plot_glow(eng, x, y, TRACE_CORE - (TRACE_CORE - PHOSPHOR_HALO) * coverage / SUBPIXEL);
            plot_glow(eng, x, y + 1, PHOSPHOR_HALO + (TRACE_CORE - PHOSPHOR_HALO) * coverage / SUBPIXEL);
            plot_glow(eng, x, y + 2, PHOSPHOR_HALO * coverage / SUBPIXEL);
        }
        return;
    }

    // For steep segments distribute coverage across columns to avoid steps and holes.
    int first_y = (y0_q8 + SUBPIXEL / 2) / SUBPIXEL;
    int last_y = (y1_q8 + SUBPIXEL / 2) / SUBPIXEL;
    int direction = dy_q8 > 0 ? 1 : -1;
    for (int y = first_y; ; y += direction) {
        int x_q8 = x0 * SUBPIXEL + (y * SUBPIXEL - y0_q8) * (dx * SUBPIXEL) / dy_q8;
        if (x_q8 < x0 * SUBPIXEL) x_q8 = x0 * SUBPIXEL;
        if (x_q8 > x1 * SUBPIXEL) x_q8 = x1 * SUBPIXEL;
        int x = x_q8 / SUBPIXEL;
        int coverage = x_q8 % SUBPIXEL;
        plot_glow(eng, x, y, TRACE_CORE - (TRACE_CORE - PHOSPHOR_HALO) * coverage / SUBPIXEL);
        plot_glow(eng, x + 1, y, TRACE_CORE * coverage / SUBPIXEL);
        if (y == last_y) break;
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
    if (target_bpm == 0) target_bpm = STANDBY_BPM;

    ecg_engine_set_color(eng, color);

    // Pixels stay visible through a normal sweep and fade before a frozen sweep wraps.
    eng->decay_frame = !eng->decay_frame;
    if (eng->decay_frame) {
        const size_t total_px = (size_t)ECG_SCOPE_W * eng->height;
        for (size_t i = 0; i < total_px; i++) {
            uint8_t level = eng->trail[i];
            eng->trail[i] = level - (level > 0) - (level > 144);
        }
    }

    // Scale the 320px protocol sweep into the narrower viewport without changing its period.
    const float peak_brightness = (state == PK_STATE_FROZEN) ? 0.25f : 1.0f;
    const unsigned sweep_speed = (state == PK_STATE_FROZEN) ? 45U : 96U;
    const float sweep_scale = (float)ECG_SCOPE_W / LCD_WIDTH;
    int old_x = (int)eng->sweep_x;
    uint32_t beat;
    clock_ms %= PK_ECG_CLOCK_PERIOD_MS;
    if (synchronized) {
        eng->smoothed_bpm = target_bpm;
        eng->smoothed_amp = target_amp;
        uint32_t cycle = clock_ms * target_bpm + phase_offset;
        beat = (cycle / 60000U) % (PK_ECG_CLOCK_PERIOD_MS / 60000U * target_bpm);
        eng->phase = (float)(cycle % 60000U) / 60000.0f;
        float since_peak = eng->phase - r_peak_phase;
        if (since_peak < 0) since_peak += 1.0f;
        eng->r_flash = peak_brightness * expf(-7.2f * since_peak * 60.0f / target_bpm);
        eng->sweep_x = (float)((clock_ms * sweep_speed) % (LCD_WIDTH * 1000U)) * (sweep_scale / 1000.0f);
    } else {
        float alpha = 1.0f - expf(-dt_sec * 6.0f);
        eng->smoothed_bpm += ((float)target_bpm - eng->smoothed_bpm) * alpha;
        eng->smoothed_amp += (target_amp - eng->smoothed_amp) * alpha;
        float prev_phase = eng->phase;
        eng->phase += eng->smoothed_bpm / 60.0f * dt_sec;
        bool wrapped = eng->phase >= 1.0f;
        if (wrapped) {
            eng->phase -= 1.0f;
            eng->local_beat++;
        }
        beat = eng->local_beat;
        bool crossed_peak = wrapped ? prev_phase < r_peak_phase || eng->phase >= r_peak_phase
                                   : prev_phase < r_peak_phase && eng->phase >= r_peak_phase;
        eng->r_flash = crossed_peak ? peak_brightness : eng->r_flash * expf(-dt_sec * 7.2f);
        eng->sweep_x += sweep_speed * sweep_scale * dt_sec;
        if (eng->sweep_x >= ECG_SCOPE_W) eng->sweep_x -= ECG_SCOPE_W;
    }
    if (eng->r_flash < 0.005f) eng->r_flash = 0.0f;

    int curr_x = (int)eng->sweep_x;
    if (curr_x < 0) curr_x = 0;
    if (curr_x >= ECG_SCOPE_W) curr_x = ECG_SCOPE_W - 1;

    // Clear the swept columns and a fresh blanking band even after a host clock correction.
    int delta_x = curr_x - old_x;
    if (delta_x < 0) delta_x += ECG_SCOPE_W;
    if (delta_x > 24) delta_x = 0; // A clock correction must not erase a whole sweep.
    for (int step = 1 - delta_x; step <= ECG_ERASE_W; step++) {
        int gx = (curr_x + step + ECG_SCOPE_W) % ECG_SCOPE_W;
        for (int y = 0; y < eng->height; y++) {
            eng->trail[y * ECG_SCOPE_W + gx] = 0;
        }
    }

    float sample = ecg_sample_physiological(eng->phase, eng->smoothed_amp, target_bpm, state, beat, clock_ms);
    int curr_y_q8 = (int)lroundf((0.56f - 0.45f * sample) * eng->height * SUBPIXEL);
    if (curr_y_q8 < 4 * SUBPIXEL) curr_y_q8 = 4 * SUBPIXEL;
    if (curr_y_q8 > (eng->height - 5) * SUBPIXEL) curr_y_q8 = (eng->height - 5) * SUBPIXEL;

    int unwrapped_x = curr_x < eng->prev_px ? curr_x + ECG_SCOPE_W : curr_x;
    if (eng->has_prev && unwrapped_x - eng->prev_px <= 24) {
        draw_trace_segment(eng, eng->prev_px, eng->prev_y_q8, unwrapped_x, curr_y_q8);
    } else {
        draw_trace_segment(eng, curr_x, curr_y_q8, curr_x, curr_y_q8);
        eng->has_prev = true;
    }

    eng->prev_px = curr_x;
    eng->prev_y_q8 = curr_y_q8;

    if (out_head_x) *out_head_x = curr_x;
    if (out_head_y) *out_head_y = (curr_y_q8 + SUBPIXEL / 2) / SUBPIXEL;
}

static void graticule_pixel(uint16_t *row, const uint8_t *trail, int x, uint16_t color)
{
    if (trail[x] < 16) row[x] = color;
}

void ecg_engine_composite(const ecg_engine_t *eng,
                          uint16_t *dst,
                          int stride,
                          int head_x)
{
    if (!eng || !dst || stride < ECG_SCOPE_W || head_x < 0 || head_x >= ECG_SCOPE_W) return;

    const int mid_x = ECG_SCOPE_W / 2;
    const int mid_y = eng->height / 2;
    const uint16_t axis[] = {pk_rgb565(16, 40, 48), pk_rgb565(14, 36, 43)};
    const uint16_t mark[] = {pk_rgb565(24, 56, 64), pk_rgb565(22, 50, 58)};
    int gap_start = head_x + 1;
    int gap_end = gap_start + ECG_ERASE_W;
    int tail = gap_end > ECG_SCOPE_W ? gap_end - ECG_SCOPE_W : 0;
    int end = gap_end - tail;

    for (int y = 0; y < eng->height; y++) {
        int scan = y & 1;
        const uint16_t *lut = eng->phosphor_lut[scan];
        const uint8_t *trail = &eng->trail[y * ECG_SCOPE_W];
        uint16_t *row = &dst[y * stride];
        for (int x = 0; x < ECG_SCOPE_W; x++) {
            row[x] = lut[trail[x]];
        }

        int from_center = abs(y - mid_y);
        graticule_pixel(row, trail, mid_x, axis[scan]);
        if (from_center == 0) {
            for (int x = 3; x < ECG_SCOPE_W - 3; x++) {
                graticule_pixel(row, trail, x, axis[scan]);
            }
        } else if (from_center <= 4) {
            int step = from_center <= 2 ? 8 : 24;
            for (int x = mid_x % step + step; x < ECG_SCOPE_W - 3; x += step) {
                graticule_pixel(row, trail, x, mark[scan]);
            }
        }
        if (from_center % 8 == 0 && from_center > 0 && y > 2 && y < eng->height - 3) {
            int tick = from_center % 24 == 0 ? 4 : 2;
            for (int x = mid_x - tick; x <= mid_x + tick; x++) {
                graticule_pixel(row, trail, x, mark[scan]);
            }
        }

        int from_edge = y < mid_y ? y : eng->height - 1 - y;
        if (from_edge >= 1 && from_edge <= 7) {
            int corner_width = from_edge == 1 ? 7 : 1;
            for (int dx = 0; dx < corner_width; dx++) {
                graticule_pixel(row, trail, 3 + dx, mark[scan]);
                graticule_pixel(row, trail, ECG_SCOPE_W - 4 - dx, mark[scan]);
            }
        }

        memset(row + gap_start, 0, (size_t)(end - gap_start) * sizeof(*row));
        if (tail > 0) memset(row, 0, (size_t)tail * sizeof(*row));
    }
}

void ecg_engine_draw_head(const ecg_engine_t *eng, uint16_t *dst, int stride, int head_x, int head_y)
{
    if (!eng || !dst || stride < ECG_SCOPE_W || head_x < 0 || head_x >= ECG_SCOPE_W) return;
    int tail = head_x + 1 + ECG_ERASE_W - ECG_SCOPE_W;
    if (tail < 0) tail = 0;
    // The halo trails the white-hot head so the next ten columns stay pure black.
    for (int dy = -3; dy <= 3; dy++) {
        int py = head_y + dy;
        if (py < 0 || py >= eng->height) continue;
        for (int dx = -3; dx <= 0; dx++) {
            int px = head_x + dx;
            if (px < tail || px >= ECG_SCOPE_W) continue;
            int d2 = dx * dx + dy * dy;
            if (d2 > 9) continue;
            int idx = py * ECG_SCOPE_W + px;
            uint8_t level = d2 == 0 ? 255 : d2 <= 4 ? PHOSPHOR_NEON : PHOSPHOR_HALO;
            if (level > eng->trail[idx]) dst[py * stride + px] = eng->phosphor_lut[d2 == 0 ? 0 : py & 1][level];
        }
    }
}
