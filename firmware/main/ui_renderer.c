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

enum {
    SIDEBAR_W = LCD_WIDTH - UI_SIDEBAR_X,
    READOUT_CENTER = UI_SIDEBAR_X + SIDEBAR_W / 2,
    FIELD_X = UI_SIDEBAR_X + 6,
    FIELD_W = SIDEBAR_W - 12,
};

static const display_region_t scope_region = {0, UI_SCOPE_Y, UI_SCOPE_W, UI_SCOPE_H};
static const display_region_t bpm_region = {FIELD_X, 17, FIELD_W, 49};
static const display_region_t mode_region = {FIELD_X, 71, FIELD_W, 41};
static const display_region_t dots_region = {FIELD_X, 120, FIELD_W, 36};
static const display_region_t status_region = {0, UI_STATUS_Y, UI_SCOPE_W, LCD_HEIGHT - UI_STATUS_Y};
static const display_region_t gate_hold_region = {12, 126, 296, 34};

enum {
    WELCOME_DURATION_MS = 1800,
    WELCOME_SCALE = 2,
    WELCOME_GAP = 1,
    WELCOME_CHARS = (LCD_WIDTH - 40 + WELCOME_GAP) / (5 * WELCOME_SCALE + WELCOME_GAP),
    WELCOME_LINE_WIDTH = WELCOME_CHARS * (5 * WELCOME_SCALE + WELCOME_GAP) - WELCOME_GAP,
};

static void draw_welcome_line(uint16_t *fb, const char *text, int y)
{
    int width = font_measure_text(text, WELCOME_SCALE, WELCOME_GAP);
    if (width > WELCOME_LINE_WIDTH) width = WELCOME_LINE_WIDTH;
    font_draw_text_fit(fb, LCD_WIDTH, LCD_HEIGHT, (LCD_WIDTH - width) / 2, y, text,
                       pk_rgb565(152, 255, 208), WELCOME_SCALE, WELCOME_GAP, width);
}

static void render_welcome(uint16_t *fb, const char *text)
{
    fill_rect(fb, 0, 0, LCD_WIDTH, LCD_HEIGHT, 0);
    for (int y = 3; y < LCD_HEIGHT; y += 4) {
        fill_rect(fb, 0, y, LCD_WIDTH, 1, pk_rgb565(0, 8, 8));
    }

    const uint16_t corner = pk_rgb565(16, 52, 51);
    for (int side = 0; side < 2; side++) {
        int x = side ? LCD_WIDTH - 13 : 12;
        int arm_x = side ? x - 10 : x;
        fill_rect(fb, arm_x, 12, 11, 1, corner);
        fill_rect(fb, arm_x, LCD_HEIGHT - 13, 11, 1, corner);
        fill_rect(fb, x, 12, 1, 8, corner);
        fill_rect(fb, x, LCD_HEIGHT - 20, 1, 8, corner);
    }
    const char *label = "PULSEKEY // BOOT";
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, (LCD_WIDTH - font_measure_text(label, 1, 1)) / 2,
                   25, label, pk_rgb565(93, 160, 149), 1, 1);

    text += strspn(text, " ");
    const int center_y = (LCD_HEIGHT - 7 * WELCOME_SCALE) / 2;
    if (strlen(text) <= WELCOME_CHARS) {
        draw_welcome_line(fb, text, center_y);
        return;
    }

    size_t split = WELCOME_CHARS;
    while (split > 0 && text[split] != ' ') split--;
    if (split == 0) split = WELCOME_CHARS;
    const char *second = text + split;
    second += strspn(second, " ");
    while (split > 0 && text[split - 1] == ' ') split--;
    char first[WELCOME_CHARS + 1];
    memcpy(first, text, split);
    first[split] = '\0';
    draw_welcome_line(fb, first, *second ? center_y - 10 : center_y);
    if (*second) draw_welcome_line(fb, second, center_y + 10);
}

static const char *status_summary(const char *msg)
{
    for (size_t i = 0; i < sizeof(status_styles) / sizeof(status_styles[0]); i++) {
        const char *label = status_styles[i].label;
        size_t len = strlen(label);
        if (strncmp(msg, label, len) == 0 && msg[len] == ':') {
            msg += len + 1;
            return msg + strspn(msg, " \t");
        }
    }
    return msg;
}

static void draw_capsule(uint16_t *fb, int left, int right, int cy, int radius, uint16_t color)
{
    fill_rect(fb, left, cy - radius, right - left + 1, 2 * radius + 1, color);
    draw_filled_circle(fb, left, cy, radius, color);
    draw_filled_circle(fb, right, cy, radius, color);
}

static void render_readout(uint16_t *fb, uint16_t bpm, uint16_t color)
{
    fill_rect(fb, bpm_region.x, bpm_region.y, bpm_region.w, bpm_region.h, pk_rgb565(8, 12, 16));
    font_draw_number7(fb, LCD_WIDTH, LCD_HEIGHT, READOUT_CENTER, 17, bpm, color);
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, READOUT_CENTER - 8, 59, "BPM", color, 1, 1);
}

static void render_mode(uint16_t *fb, const ui_view_state_t *view, unsigned state)
{
    uint16_t bg = pk_rgb565(8, 12, 16);
    fill_rect(fb, mode_region.x, mode_region.y, mode_region.w, mode_region.h, bg);
    const char *label = status_styles[state].label;
    pk_rgb8_t tint = status_styles[state].accent;
    uint16_t accent = pk_rgb565(tint.r, tint.g, tint.b);
    const int cy = 83;
    draw_capsule(fb, READOUT_CENTER - 16, READOUT_CENTER + 16, cy, 10, pk_blend_rgb565(bg, accent, 110));
    draw_capsule(fb, READOUT_CENTER - 16, READOUT_CENTER + 16, cy, 9, pk_blend_rgb565(bg, accent, 35));
    font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, READOUT_CENTER - font_measure_text(label, 2, 1) / 2,
                   cy - 7, label, accent, 2, 1);

    const char *agent = view->agent[0] ? view->agent : "PulseKey";
    int width = font_measure_text(agent, 1, 1);
    if (width > 59) width = 59;
    uint16_t text = view->online ? pk_rgb565(203, 213, 225) : pk_rgb565(113, 151, 170);
    font_draw_text_fit(fb, LCD_WIDTH, LCD_HEIGHT, READOUT_CENTER - width / 2, 103, agent, text, 1, 1, width);
}

static void render_dots(uint16_t *fb, const uint8_t dots[PK_MAX_DOTS])
{
    uint16_t bg = pk_rgb565(8, 12, 16);
    fill_rect(fb, dots_region.x, dots_region.y, dots_region.w, dots_region.h, bg);
    for (int i = 0; i < PK_MAX_DOTS; i++) {
        int cx = READOUT_CENTER + (i % 3 - 1) * 18;
        int cy = 128 + i / 3 * 19;
        uint16_t color = dot_color_for_state(dots[i]);
        uint16_t rim = dots[i] == PK_DOT_OFF ? pk_rgb565(23, 39, 49) : pk_blend_rgb565(bg, color, 82);
        draw_filled_circle(fb, cx, cy, 5, rim);
        draw_filled_circle(fb, cx, cy, dots[i] == PK_DOT_OFF ? 2 : 3, color);
    }
}

static void render_status(uint16_t *fb, const ui_view_state_t *view)
{
    uint16_t border = pk_rgb565(14, 37, 45);
    fill_rect(fb, 0, UI_STATUS_Y, UI_SCOPE_W, LCD_HEIGHT - UI_STATUS_Y, 0);
    fill_rect(fb, 0, UI_STATUS_Y, UI_SCOPE_W, 1, border);
    fill_rect(fb, 82, UI_STATUS_Y + 7, 1, 9, border);
    const char *agent = view->agent[0] ? view->agent : "PulseKey";
    const int y = UI_STATUS_Y + 8;
    font_draw_text_fit(fb, LCD_WIDTH, LCD_HEIGHT, 8, y, agent, pk_rgb565(126, 172, 188), 1, 1, 69);
    font_draw_text_fit(fb, LCD_WIDTH, LCD_HEIGHT, 90, y, status_summary(view->msg),
                       pk_rgb565(203, 213, 225), 1, 1, UI_SCOPE_W - 98);
}

static void render_gate_overlay(uint16_t *fb, const ui_view_state_t *view, bool pulse_hi, uint32_t secs)
{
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

    const int bar_x = gate_hold_region.x;
    const int bar_y = gate_hold_region.y;
    const int bar_w = gate_hold_region.w;
    const int bar_h = gate_hold_region.h;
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

static size_t render_gate(ui_renderer_t *ui, uint16_t *fb, const ui_view_state_t *view,
                          uint32_t now_ms, display_region_t dirty[UI_MAX_DIRTY_REGIONS])
{
    bool pulse = ((now_ms / 140U) % 2U) == 0;
    uint32_t seconds = (view->gate_remaining_ms + 999U) / 1000U;
    size_t count = 0;
    if (!ui->gate_shown || strcmp(ui->last_gate_agent, view->gate_agent) != 0 ||
        strcmp(ui->last_gate_rule, view->gate_rule) != 0 || strcmp(ui->last_gate_cmd, view->gate_cmd) != 0) {
        dirty[count++] = (display_region_t){0, 0, LCD_WIDTH, LCD_HEIGHT};
        memcpy(ui->last_gate_agent, view->gate_agent, sizeof(ui->last_gate_agent));
        memcpy(ui->last_gate_rule, view->gate_rule, sizeof(ui->last_gate_rule));
        memcpy(ui->last_gate_cmd, view->gate_cmd, sizeof(ui->last_gate_cmd));
    } else {
        bool blink = pulse != ui->last_gate_pulse;
        bool timer = seconds != ui->last_gate_seconds;
        if (blink || timer) dirty[count++] = (display_region_t){0, 0, LCD_WIDTH, timer ? 26 : 2};
        if (blink) {
            dirty[count++] = (display_region_t){0, 2, 2, LCD_HEIGHT - 4};
            dirty[count++] = (display_region_t){LCD_WIDTH - 2, 2, 2, LCD_HEIGHT - 4};
            dirty[count++] = (display_region_t){0, LCD_HEIGHT - 2, LCD_WIDTH, 2};
        }
        if (view->gate_hold_progress != ui->last_gate_progress) {
            dirty[count++] = gate_hold_region;
        }
    }
    if (count > 0) render_gate_overlay(fb, view, pulse, seconds);
    ui->last_gate_pulse = pulse;
    ui->last_gate_seconds = seconds;
    ui->last_gate_progress = view->gate_hold_progress;
    ui->gate_shown = true;
    ui->redraw_all = true;
    return count;
}

void ui_renderer_init(ui_renderer_t *ui)
{
    if (!ui) return;
    memset(ui, 0, sizeof(*ui));
    ui->redraw_all = true;
}

static void render_scope(ui_renderer_t *ui, uint16_t *fb, const ui_view_state_t *view,
                         float dt_sec, uint32_t now_ms)
{
    unsigned count = view->lane_count;
    if (count > PK_MAX_LANES) count = PK_MAX_LANES;
    unsigned tracks = count ? count : 1;
    int32_t elapsed_ms = (int32_t)(now_ms - view->ecg_received_ms);
    uint32_t clock_ms = view->has_ecg_ms
        ? (view->ecg_ms + (elapsed_ms > 0 ? (uint32_t)elapsed_ms : 0)) % PK_ECG_CLOCK_PERIOD_MS
        : now_ms;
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
        int offset = (int)i * (UI_SCOPE_H + 1) / (int)tracks;
        int next = (int)(i + 1) * (UI_SCOPE_H + 1) / (int)tracks;
        int height = next - offset - 1;
        int y = UI_SCOPE_Y + offset;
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
        ecg_engine_composite(engine, &fb[y * LCD_WIDTH], LCD_WIDTH, head_x);

        if (tracks > 1 && lane->tag[0]) {
            // A fixed instrument label sits above the phosphor and blanking layers.
            uint16_t color = pk_rgb565(lane->color.r, lane->color.g, lane->color.b);
            int width = font_measure_text(lane->tag, 1, 1) + 8;
            fill_rect(fb, 5, y + 3, width, 11, pk_blend_rgb565(0, color, 40));
            fill_rect(fb, 5, y + 3, 2, 11, color);
            font_draw_text(fb, LCD_WIDTH, LCD_HEIGHT, 10, y + 5, lane->tag, color, 1, 1);
        }
        ecg_engine_draw_head(engine, &fb[y * LCD_WIDTH], LCD_WIDTH, head_x, head_y);
        if (i + 1 < tracks) {
            fill_rect(fb, 0, y + height, UI_SCOPE_W, 1, 0);
            for (int x = 0; x < UI_SCOPE_W; x += 8) {
                fill_rect(fb, x, y + height, 4, 1, pk_rgb565(14, 37, 45));
            }
        }
        // All flashes share a decay rate, so the strongest pulse is the latest peak.
        if (engine->r_flash > ui->rgb_flash) {
            ui->rgb_flash = engine->r_flash;
            ui->rgb_color = lane->color;
        }
    }
}

size_t ui_renderer_render(ui_renderer_t *ui,
                          uint16_t *fb,
                          const ui_view_state_t *view,
                          float dt_sec,
                          uint32_t now_ms,
                          display_region_t dirty[UI_MAX_DIRTY_REGIONS])
{
    if (!ui || !fb || !view || !dirty) return 0;
    const display_region_t full = {0, 0, LCD_WIDTH, LCD_HEIGHT};
    if (view->gate_active) {
        ui->welcome_state = UI_WELCOME_DONE;
        return render_gate(ui, fb, view, now_ms, dirty);
    }
    ui->gate_shown = false;

    if (ui->welcome_state != UI_WELCOME_DONE && view->boot_welcome[0]) {
        ui->rgb_color = view->color;
        if (ui->welcome_state == UI_WELCOME_PENDING) {
            ui->welcome_state = UI_WELCOME_SHOWING;
            ui->welcome_started_ms = now_ms;
            render_welcome(fb, view->boot_welcome);
            dirty[0] = full;
            return 1;
        }
        if (now_ms - ui->welcome_started_ms < WELCOME_DURATION_MS) return 0;
    }
    ui->welcome_state = UI_WELCOME_DONE;

    if (ui->redraw_all) {
        uint16_t border = pk_rgb565(14, 37, 45);
        fill_rect(fb, 0, 0, UI_SCOPE_W, UI_SCOPE_Y, 0);
        fill_rect(fb, 3, 0, 7, 1, border);
        fill_rect(fb, UI_SCOPE_W / 2 - 1, 0, 3, 1, border);
        fill_rect(fb, UI_SCOPE_W - 10, 0, 7, 1, border);
        fill_rect(fb, UI_SIDEBAR_X, 0, SIDEBAR_W, LCD_HEIGHT, pk_rgb565(8, 12, 16));
        fill_rect(fb, UI_SIDEBAR_X, 0, 1, LCD_HEIGHT, border);
        fill_rect(fb, FIELD_X, 68, FIELD_W, 1, border);
        fill_rect(fb, FIELD_X, 115, FIELD_W, 1, border);
    }

    render_scope(ui, fb, view, dt_sec, now_ms);
    size_t count = 0;
    dirty[count++] = scope_region;

    unsigned state = (unsigned)view->state;
    if (state >= sizeof(status_styles) / sizeof(status_styles[0])) state = PK_STATE_IDLE;
    pk_rgb8_t tint = state == PK_STATE_RUNNING || state == PK_STATE_IDLE ? view->color : status_styles[state].accent;
    if (!(tint.r || tint.g || tint.b)) tint = status_styles[state].accent;
    uint16_t color = pk_rgb565(tint.r, tint.g, tint.b);
    bool agent_changed = strcmp(ui->last_agent, view->agent) != 0;
    if (ui->redraw_all || ui->last_bpm != view->bpm || ui->last_readout_color != color) {
        render_readout(fb, view->bpm, color);
        dirty[count++] = bpm_region;
        ui->last_bpm = view->bpm;
        ui->last_readout_color = color;
    }
    if (ui->redraw_all || agent_changed || ui->last_state != view->state || ui->last_online != view->online) {
        render_mode(fb, view, state);
        dirty[count++] = mode_region;
        ui->last_state = view->state;
        ui->last_online = view->online;
    }
    if (ui->redraw_all || memcmp(ui->last_dots, view->dots, sizeof(ui->last_dots)) != 0) {
        render_dots(fb, view->dots);
        dirty[count++] = dots_region;
        memcpy(ui->last_dots, view->dots, sizeof(ui->last_dots));
    }
    if (ui->redraw_all || agent_changed || strcmp(ui->last_msg, view->msg) != 0) {
        render_status(fb, view);
        dirty[count++] = status_region;
        memcpy(ui->last_msg, view->msg, sizeof(ui->last_msg));
    }
    memcpy(ui->last_agent, view->agent, sizeof(ui->last_agent));
    if (ui->redraw_all) {
        ui->redraw_all = false;
        dirty[0] = full;
        return 1;
    }
    return count;
}
