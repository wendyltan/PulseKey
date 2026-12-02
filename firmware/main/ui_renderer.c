#include "ui_renderer.h"
#include "board_config.h"
#include "font_bitmap.h"

#include <stdio.h>
#include <string.h>

static void fill_rect(uint16_t *fb, int x, int y, int w, int h, uint16_t color)
{
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > LCD_WIDTH) w = LCD_WIDTH - x;
    if (y + h > LCD_HEIGHT) h = LCD_HEIGHT - y;
    if (w <= 0 || h <= 0) return;

    for (int row = y; row < y + h; row++) {
        uint16_t *dst = &fb[row * LCD_WIDTH + x];
        for (int col = 0; col < w; col++) {
            dst[col] = color;
        }
    }
}

static void draw_rect_outline(uint16_t *fb, int x, int y, int w, int h, int thickness, uint16_t color)
{
    fill_rect(fb, x, y, w, thickness, color);
    fill_rect(fb, x, y + h - thickness, w, thickness, color);
    fill_rect(fb, x, y, thickness, h, color);
    fill_rect(fb, x + w - thickness, y, thickness, h, color);
}

static void draw_filled_circle(uint16_t *fb, int cx, int cy, int r, uint16_t color)
{
    int r2 = r * r;
    for (int dy = -r; dy <= r; dy++) {
        int py = cy + dy;
        if (py < 0 || py >= LCD_HEIGHT) continue;
        for (int dx = -r; dx <= r; dx++) {
            int px = cx + dx;
            if (px < 0 || px >= LCD_WIDTH) continue;
            if (dx * dx + dy * dy <= r2) {
                fb[py * LCD_WIDTH + px] = color;
            }
        }
    }
}

static uint16_t dot_color_for_state(uint8_t dot_state)
{
    switch (dot_state) {
    case PK_DOT_IDLE:    return pk_rgb565(56, 189, 248);  // Ice blue
    case PK_DOT_RUNNING: return pk_rgb565(16, 185, 129);  // Emerald
    case PK_DOT_WAITING: return pk_rgb565(245, 158, 11);  // Amber
    case PK_DOT_ERROR:   return pk_rgb565(239, 68, 68);   // Crimson
    default:             return pk_rgb565(26, 42, 54);    // Off / dim slate
    }
}

static const struct {
    const char *label;
    pk_rgb8_t accent;
} status_styles[] = {
    [PK_STATE_IDLE]    = {"IDLE", {122, 155, 181}},
    [PK_STATE_RUNNING] = {"RUN",  { 52, 211, 153}},
    [PK_STATE_WAITING] = {"WAIT", {251, 191,  36}},
    [PK_STATE_ERROR]   = {"ERR",  {251,  65,  92}},
    [PK_STATE_FROZEN]  = {"FRZ",  {125, 132, 144}},
};

static const char *status_summary(const char *msg)
{
    for (size_t i = 0; i < sizeof(status_styles) / sizeof(status_styles[0]); i++) {
        const char *label = status_styles[i].label;
        size_t len = strlen(label);
        if (strncmp(msg, label, len) == 0 && msg[len] == ':' && msg[len + 1] == ' ') {
            return msg + len + 2;
        }
    }
    return msg;
}

static void render_top_bar(uint16_t *fb, const ui_view_state_t *view)
{
    uint16_t bar_bg = pk_rgb565(4, 6, 9);
    uint16_t border = pk_rgb565(16, 26, 34);
    uint16_t title_c = view->online ? pk_rgb565(241, 245, 249) : pk_rgb565(125, 211, 252);

    fill_rect(fb, 0, UI_TOP_BAR_Y, LCD_WIDTH, UI_TOP_BAR_H - 1, bar_bg);
    fill_rect(fb, 0, UI_TOP_BAR_H - 1, LCD_WIDTH, 1, border);

    // Top-left: dominant Agent name (scale=2 -> 10x14, pitch 11, fits 16 chars in 176px)
    const char *agent = view->agent[0] ? view->agent : "PulseKey";
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, 8, 5, agent, title_c, 2, 1);

    // Top-right: 6 parallel harness status dots
    const int start_x = 234;
    const int step_x = 14;
    const int cy = 11;
    uint16_t ring_c = pk_rgb565(30, 50, 68);
    for (int i = 0; i < PK_MAX_DOTS; i++) {
        int cx = start_x + i * step_x;
        uint8_t ds = view->dots[i];
        uint16_t c = dot_color_for_state(ds);
        if (ds == PK_DOT_OFF) {
            draw_filled_circle(fb, cx, cy, 4, ring_c);
            draw_filled_circle(fb, cx, cy, 2, c);
        } else {
            draw_filled_circle(fb, cx, cy, 5, pk_blend_rgb565(bar_bg, c, 90));
            draw_filled_circle(fb, cx, cy, 4, c);
        }
    }
}

static void draw_capsule(uint16_t *fb, int left, int right, int cy, int radius, uint16_t color)
{
    fill_rect(fb, left, cy - radius, right - left + 1, 2 * radius + 1, color);
    draw_filled_circle(fb, left, cy, radius, color);
    draw_filled_circle(fb, right, cy, radius, color);
}

static void render_bottom_bar(uint16_t *fb, const ui_view_state_t *view)
{
    uint16_t bar_bg = pk_rgb565(4, 6, 9);
    fill_rect(fb, 0, UI_BOT_BAR_Y, LCD_WIDTH, 1, pk_rgb565(16, 26, 34));
    fill_rect(fb, 0, UI_BOT_BAR_Y + 1, LCD_WIDTH, UI_BOT_BAR_H - 1, bar_bg);

    unsigned state = (unsigned)view->state;
    if (state >= sizeof(status_styles) / sizeof(status_styles[0])) state = PK_STATE_IDLE;
    const char *label = status_styles[state].label;
    pk_rgb8_t tint = status_styles[state].accent;
    uint16_t accent = pk_rgb565(tint.r, tint.g, tint.b);
    const int cy = UI_BOT_BAR_Y + UI_BOT_BAR_H / 2;
    const int badge_left = 19, badge_right = 52;
    draw_capsule(fb, badge_left, badge_right, cy, 11, pk_blend_rgb565(bar_bg, accent, 110));
    draw_capsule(fb, badge_left, badge_right, cy, 10, pk_blend_rgb565(bar_bg, accent, 38));
    int label_x = (badge_left + badge_right + 1 - font_measure_text(label, 2, 1)) / 2;
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, label_x, cy - 7, label, accent, 2, 1);

    char bpm[6];
    snprintf(bpm, sizeof(bpm), "%u", (unsigned)view->bpm);
    int bpm_width = font_measure_text(bpm, 3, 2);
    const int bpm_edge = LCD_WIDTH - 8;
    int reserve = font_measure_text("180", 3, 2);
    if (bpm_width > reserve) reserve = bpm_width;
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, bpm_edge - bpm_width, cy - 10, bpm, accent, 3, 2);

    const int summary_x = 76;
    int available = bpm_edge - reserve - 12 - summary_x;
    const char *msg = status_summary(view->msg);
    int scale = font_measure_text(msg, 2, 1) <= available ? 2 : 1;
    int gap = scale == 2 ? 1 : 2;
    char clipped[PK_MAX_MSG_LEN + 1];
    if (font_measure_text(msg, scale, gap) > available) {
        size_t fit = (size_t)(available + gap) / (5 * scale + gap);
        memcpy(clipped, msg, fit - 3);
        memcpy(clipped + fit - 3, "...", 4);
        msg = clipped;
    }
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, summary_x, cy - (7 * scale) / 2,
                   msg, pk_rgb565(203, 213, 225), scale, gap);
}

static void render_gate_overlay(uint16_t *fb, const ui_view_state_t *view, uint32_t now_ms)
{
    bool pulse_hi = ((now_ms / 140) % 2) == 0;
    uint16_t bg = pk_rgb565(24, 4, 8);
    uint16_t banner = pk_rgb565(185, 28, 28);
    uint16_t frame_c = pulse_hi ? pk_rgb565(239, 68, 68) : pk_rgb565(153, 27, 27);
    uint16_t white = pk_rgb565(255, 255, 255);
    uint16_t amber = pk_rgb565(251, 191, 36);
    uint16_t cmd_c = pk_rgb565(254, 226, 226);

    fill_rect(fb, 0, 0, LCD_WIDTH, LCD_HEIGHT, bg);
    draw_rect_outline(fb, 0, 0, LCD_WIDTH, LCD_HEIGHT, 2, frame_c);

    // Header banner (y=2..26)
    fill_rect(fb, 2, 2, LCD_WIDTH - 4, 24, banner);
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, 8, 7, "GATE", white, 2, 1);
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, 64, 7,
                   view->gate_agent[0] ? view->gate_agent : "Agent", cmd_c, 2, 1);

    char timer_buf[12];
    uint32_t secs = (view->gate_remaining_ms + 999U) / 1000U;
    snprintf(timer_buf, sizeof(timer_buf), "%lus", (unsigned long)secs);
    int tw = font_measure_text(timer_buf, 2, 1);
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, LCD_WIDTH - 8 - tw, 7, timer_buf, white, 2, 1);

    // Rule badge (y=32..50), truncated to 27 chars so 32-char rules stay inside frame
    const char *raw_rule = view->gate_rule[0] ? view->gate_rule : "confirm";
    char rule_disp[28];
    size_t rlen = strlen(raw_rule);
    if (rlen > 27) {
        memcpy(rule_disp, raw_rule, 24);
        memcpy(rule_disp + 24, "...", 4);
    } else {
        memcpy(rule_disp, raw_rule, rlen + 1);
    }
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, 10, 34, rule_disp, amber, 2, 1);

    // Wrap at a space when practical, with a hard limit for long tokens.
    const size_t chars_per_line = 27;
    const int max_lines = 3;
    size_t cmd_len = strlen(view->gate_cmd);
    size_t offset = 0;
    for (int line = 0; line < max_lines && offset < cmd_len; line++) {
        char line_buf[32];
        size_t take = cmd_len - offset;
        bool more = take > chars_per_line;
        bool line_break = false;
        if (more) {
            take = chars_per_line;
            if (line < max_lines - 1) {
                for (size_t split = take; split > chars_per_line / 2; split--) {
                    if (view->gate_cmd[offset + split] == ' ') {
                        take = split;
                        line_break = true;
                        break;
                    }
                }
            }
        }
        memcpy(line_buf, view->gate_cmd + offset, take);
        line_buf[take] = '\0';
        if (more && line == max_lines - 1) {
            memcpy(line_buf + take - 3, "...", 3);
        }
        font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, 10, 56 + line * 19, line_buf, cmd_c, 2, 1);
        offset += take + (line_break ? 1 : 0);
    }

    // Bottom real-time hold progress bar (y=126..162)
    const int bar_x = 12;
    const int bar_y = 126;
    const int bar_w = 296;
    const int bar_h = 34;
    uint16_t track_bg = pk_rgb565(45, 10, 16);
    uint16_t bar_border = pk_rgb565(248, 113, 113);

    fill_rect(fb, bar_x, bar_y, bar_w, bar_h, track_bg);
    draw_rect_outline(fb, bar_x, bar_y, bar_w, bar_h, 2, bar_border);

    float prog = view->gate_hold_progress;
    if (prog < 0.0f) prog = 0.0f;
    if (prog > 1.0f) prog = 1.0f;
    int fill_w = (int)((float)(bar_w - 4) * prog);
    if (fill_w > 0) {
        uint16_t fill_c = (prog > 0.75f) ? pk_rgb565(16, 185, 129) : pk_rgb565(245, 158, 11);
        fill_rect(fb, bar_x + 2, bar_y + 2, fill_w, bar_h - 4, fill_c);
    }

    const char *prompt = (prog > 0.01f) ? "HOLDING TO APPROVE" : "HOLD:APPROVE  TAP:DENY";
    int pw = font_measure_text(prompt, 2, 1);
    int px = bar_x + (bar_w - pw) / 2;
    int py = bar_y + (bar_h - 14) / 2;
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, px, py, prompt, white, 2, 1);
}

void ui_renderer_init(ui_renderer_t *ui)
{
    if (!ui) return;
    memset(ui, 0, sizeof(*ui));
    ui->top_dirty = true;
    ui->bot_dirty = true;
}

static void render_scope(ui_renderer_t *ui, uint16_t *fb, const ui_view_state_t *view,
                         float dt_sec, uint32_t now_ms)
{
    unsigned count = view->lane_count;
    if (count > PK_MAX_LANES) count = PK_MAX_LANES;
    unsigned tracks = count ? count : 1;
    int height = ECG_SCOPE_H / (int)tracks;
    int spacing = tracks == 3 ? 1 : 0;
    int32_t elapsed_ms = (int32_t)(now_ms - view->ecg_received_ms);
    uint32_t clock_ms = (view->ecg_ms + (elapsed_ms > 0 ? (uint32_t)elapsed_ms : 0)) % PK_ECG_CLOCK_PERIOD_MS;
    bool reset_tracks = ui->active_tracks != tracks || ui->used_host_clock != view->has_ecg_ms;
    ui->active_tracks = (uint8_t)tracks;
    ui->used_host_clock = view->has_ecg_ms;
    ui->rgb_color = view->color;
    ui->rgb_flash = -1.0f;
    const pk_pulse_lane_t legacy = {
        .bpm = view->bpm, .amp = view->amp, .state = view->state, .color = view->color
    };
    for (unsigned i = 0; i < tracks; i++) {
        const pk_pulse_lane_t *lane = count ? &view->lanes[i] : &legacy;
        int offset = (int)i * (height + spacing);
        ecg_engine_t *engine = &ui->ecg[i];
        if (reset_tracks || strcmp(ui->lane_tags[i], lane->tag) != 0) {
            ecg_engine_init(engine, &ui->phosphor[offset * ECG_SCOPE_W], height);
            engine->phase = (float)i / 3.0f;
            memcpy(ui->lane_tags[i], lane->tag, sizeof(lane->tag));
        }
        int head_x, head_y;
        uint16_t phase_offset = view->phase_count == tracks ? view->phase[i] : (uint16_t)(i * 20000U);
        ecg_engine_step(engine, dt_sec, lane->bpm, lane->amp, lane->state, lane->color,
                        view->has_ecg_ms, clock_ms, phase_offset, &head_x, &head_y);
        ecg_engine_composite(engine, &fb[(UI_SCOPE_Y + offset) * LCD_WIDTH],
                             head_x, head_y, tracks < 3);
        if (tracks > 1) {
            uint16_t color = pk_rgb565(lane->color.r, lane->color.g, lane->color.b);
            int y = UI_SCOPE_Y + offset + 2;
            int width = font_measure_text(lane->tag, 1, 1);
            fill_rect(fb, 4, y, width + 8, 11, pk_blend_rgb565(engine->grid_bg, color, 36));
            fill_rect(fb, 4, y, 2, 11, color);
            font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, 9, y + 2, lane->tag, color, 1, 1);
        }
        // All flashes share a decay rate, so the strongest pulse is the latest peak.
        if (engine->r_flash > ui->rgb_flash) {
            ui->rgb_flash = engine->r_flash;
            ui->rgb_color = lane->color;
        }
    }
    for (unsigned i = 1; i < tracks; i++) {
        int y = UI_SCOPE_Y + (int)i * (height + spacing) - spacing;
        fill_rect(fb, 0, y, LCD_WIDTH, 1, pk_rgb565(0, 0, 0));
        for (int x = 0; x < LCD_WIDTH; x += 7) {
            fill_rect(fb, x, y, 3, 1, pk_rgb565(16, 26, 34));
        }
    }
}

void ui_renderer_render(ui_renderer_t *ui,
                        uint16_t *fb,
                        const ui_view_state_t *view,
                        float dt_sec,
                        uint32_t now_ms,
                        int *out_y0,
                        int *out_y1)
{
    if (!ui || !fb || !view) return;

    if (view->gate_active) {
        render_gate_overlay(fb, view, now_ms);
        ui->prev_gate_active = true;
        ui->top_dirty = true;
        ui->bot_dirty = true;
        if (out_y0) *out_y0 = 0;
        if (out_y1) *out_y1 = LCD_HEIGHT;
        return;
    }

    if (ui->prev_gate_active) {
        ui->prev_gate_active = false;
        ui->top_dirty = true;
        ui->bot_dirty = true;
    }

    if (strcmp(ui->last_agent, view->agent) != 0 ||
        memcmp(ui->last_dots, view->dots, sizeof(ui->last_dots)) != 0 ||
        ui->last_online != view->online) {
        ui->top_dirty = true;
        memcpy(ui->last_agent, view->agent, sizeof(ui->last_agent));
        memcpy(ui->last_dots, view->dots, sizeof(ui->last_dots));
    }

    if (strcmp(ui->last_msg, view->msg) != 0 ||
        ui->last_state != view->state ||
        ui->last_bpm != view->bpm) {
        ui->bot_dirty = true;
        memcpy(ui->last_msg, view->msg, sizeof(ui->last_msg));
    }
    ui->last_bpm = view->bpm;
    ui->last_state = view->state;
    ui->last_online = view->online;

    int y0 = UI_SCOPE_Y;
    int y1 = UI_SCOPE_Y + UI_SCOPE_H;

    if (ui->top_dirty) {
        render_top_bar(fb, view);
        y0 = 0;
        ui->top_dirty = false;
    }

    render_scope(ui, fb, view, dt_sec, now_ms);

    if (ui->bot_dirty) {
        render_bottom_bar(fb, view);
        y1 = LCD_HEIGHT;
        ui->bot_dirty = false;
    }

    if (out_y0) *out_y0 = y0;
    if (out_y1) *out_y1 = y1;
}
