#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "protocol.h"
#include "ecg_synth.h"
#include "button_input.h"
#include "session_sm.h"
#include "ui_renderer.h"
#include "board_config.h"
#include "font_bitmap.h"

static void test_protocol_pulse_and_clamping(void)
{
    pk_host_msg_t msg;

    const char *vec =
        "{\"t\":\"pulse\",\"v\":1,\"agent\":\"Codex\",\"state\":\"running\","
        "\"bpm\":112,\"amp\":0.85,\"color\":\"#10B981\",\"dots\":[2,1,0,0,0,0],"
        "\"msg\":\"RUN: swift test\",\"extra_obj\":{\"nested\":[1,2,true]}}";
    assert(pk_protocol_parse_line(vec, strlen(vec), &msg));
    assert(msg.type == PK_MSG_PULSE);
    assert(msg.data.pulse.has_agent && strcmp(msg.data.pulse.agent, "Codex") == 0);
    assert(msg.data.pulse.has_state && msg.data.pulse.state == PK_STATE_RUNNING);
    assert(msg.data.pulse.has_bpm && msg.data.pulse.bpm == 112);
    assert(msg.data.pulse.has_amp && fabsf(msg.data.pulse.amp - 0.85f) < 0.001f);
    assert(msg.data.pulse.has_color &&
           msg.data.pulse.color.r == 0x10 &&
           msg.data.pulse.color.g == 0xB9 &&
           msg.data.pulse.color.b == 0x81);
    assert(msg.data.pulse.has_dots);
    assert(msg.data.pulse.dots[0] == 2 && msg.data.pulse.dots[1] == 1 && msg.data.pulse.dots[5] == 0);
    assert(msg.data.pulse.has_msg && strcmp(msg.data.pulse.msg, "RUN: swift test") == 0);

    // Boundary clamping + truncation
    const char *clamped =
        "{\"t\":\"pulse\",\"v\":1,\"agent\":\"VeryLongAgentName12345\","
        "\"state\":\"frozen\",\"bpm\":999,\"amp\":0.01,\"dots\":[9,-1,3,4,2,1,4],"
        "\"msg\":\"1234567890123456789012345678EXTRA\"}";
    assert(pk_protocol_parse_line(clamped, strlen(clamped), &msg));
    assert(msg.type == PK_MSG_PULSE);
    assert(strlen(msg.data.pulse.agent) == PK_MAX_AGENT_LEN);
    assert(msg.data.pulse.state == PK_STATE_FROZEN);
    assert(msg.data.pulse.bpm == 180);
    assert(fabsf(msg.data.pulse.amp - 0.1f) < 0.001f);
    assert(msg.data.pulse.dots[0] == 4 && msg.data.pulse.dots[1] == 0 && msg.data.pulse.dots[2] == 3);
    assert(strlen(msg.data.pulse.msg) == PK_MAX_MSG_LEN);

    const char *low_bpm = "{\"t\":\"pulse\",\"v\":1,\"bpm\":10,\"amp\":5.0}";
    assert(pk_protocol_parse_line(low_bpm, strlen(low_bpm), &msg));
    assert(msg.data.pulse.bpm == 45);
    assert(fabsf(msg.data.pulse.amp - 1.0f) < 0.001f);
}

static void test_protocol_lanes(void)
{
    pk_host_msg_t msg;
    const char *rows[] = {
        "{\"tag\":\"HYD-H\",\"color\":\"#00E5FF\",\"bpm\":118,\"amp\":0.88,\"state\":\"running\"}",
        "{\"tag\":\"SOL-H\",\"color\":\"#10B981\",\"bpm\":106,\"amp\":0.76,\"state\":\"waiting\"}",
        "{\"tag\":\"AGY\",\"color\":\"#A855F7\",\"bpm\":190,\"amp\":0.05,\"state\":\"error\"}"
    };
    for (int count = 1; count <= 3; count++) {
        char line[PK_MAX_LINE_BYTES];
        int len = snprintf(line, sizeof(line),
                           "{\"lanes\":[%s%s%s%s%s],\"t\":\"pulse\",\"bpm\":55,\"ecg_ms\":959999,\"phase\":[57150,20000,40000]}\n",
                           rows[0], count > 1 ? "," : "", count > 1 ? rows[1] : "",
                           count > 2 ? "," : "", count > 2 ? rows[2] : "");
        assert(pk_protocol_parse_line(line, (size_t)len, &msg));
        assert(msg.data.pulse.lane_count == count && msg.data.pulse.bpm == 55);
        assert(msg.data.pulse.has_ecg_ms && msg.data.pulse.ecg_ms == 959999);
        assert(msg.data.pulse.phase_count == 3 && msg.data.pulse.phase[0] == 57150);
        assert(strcmp(msg.data.pulse.lanes[0].tag, "HYD-H") == 0);
        assert(msg.data.pulse.lanes[0].color.g == 0xE5);
        if (count > 1) assert(msg.data.pulse.lanes[1].state == PK_STATE_WAITING);
        if (count > 2) {
            assert(msg.data.pulse.lanes[2].bpm == 180);
            assert(fabsf(msg.data.pulse.lanes[2].amp - 0.1f) < 0.001f);
        }
    }

    const char *bad = "{\"t\":\"pulse\",\"lanes\":[null,{},17]}";
    assert(pk_protocol_parse_line(bad, strlen(bad), &msg));
    assert(msg.data.pulse.lane_count == 0);

    char boundary[PK_MAX_LINE_BYTES + 1];
    memset(boundary, ' ', sizeof(boundary));
    const char *top = "{\"t\":\"pulse\"}";
    memcpy(boundary, top, strlen(top));
    boundary[PK_MAX_LINE_BYTES - 1] = '\n';
    assert(pk_protocol_parse_line(boundary, PK_MAX_LINE_BYTES, &msg));
    assert(!pk_protocol_parse_line(boundary, PK_MAX_LINE_BYTES + 1, &msg));
}

static void test_protocol_gate_cfg_ping_and_rejects(void)
{
    pk_host_msg_t msg;

    const char *gate =
        "{\"t\":\"gate\",\"v\":1,\"id\":\"req_001\",\"agent\":\"Codex\","
        "\"rule\":\"force_push\",\"cmd\":\"git push --force origin main\",\"timeout_ms\":30000}";
    assert(pk_protocol_parse_line(gate, strlen(gate), &msg));
    assert(msg.type == PK_MSG_GATE);
    assert(strcmp(msg.data.gate.id, "req_001") == 0);
    assert(strcmp(msg.data.gate.agent, "Codex") == 0);
    assert(strcmp(msg.data.gate.rule, "force_push") == 0);
    assert(strcmp(msg.data.gate.cmd, "git push --force origin main") == 0);
    assert(msg.data.gate.timeout_ms == 30000);

    // 32-char rule alignment with macOS GateMessage.rule
    const char *gate32 =
        "{\"t\":\"gate\",\"v\":1,\"id\":\"req_032\",\"agent\":\"Codex\","
        "\"rule\":\"12345678901234567890123456789012\",\"cmd\":\"rm -rf build\",\"timeout_ms\":15000}";
    assert(pk_protocol_parse_line(gate32, strlen(gate32), &msg));
    assert(msg.type == PK_MSG_GATE);
    assert(strlen(msg.data.gate.rule) == 32);
    assert(strcmp(msg.data.gate.rule, "12345678901234567890123456789012") == 0);

    const char *gate36 =
        "{\"t\":\"gate\",\"v\":1,\"id\":\"req_036\",\"agent\":\"Codex\","
        "\"rule\":\"12345678901234567890123456789012XXXX\",\"cmd\":\"echo ok\"}";
    assert(pk_protocol_parse_line(gate36, strlen(gate36), &msg));
    assert(strlen(msg.data.gate.rule) == PK_MAX_RULE_LEN);

    const char *cancel = "{\"t\":\"gate_cancel\",\"v\":1,\"id\":\"req_001\",\"reason\":\"timeout\"}";
    assert(pk_protocol_parse_line(cancel, strlen(cancel), &msg));
    assert(msg.type == PK_MSG_GATE_CANCEL);
    assert(strcmp(msg.data.gate_cancel.id, "req_001") == 0);
    assert(strcmp(msg.data.gate_cancel.reason, "timeout") == 0);

    // Partial cfg only sets provided flags
    const char *cfg = "{\"t\":\"cfg\",\"v\":1,\"brightness\":5,\"hold_ms\":9999}";
    assert(pk_protocol_parse_line(cfg, strlen(cfg), &msg));
    assert(msg.type == PK_MSG_CFG);
    assert(msg.data.cfg.has_brightness && msg.data.cfg.brightness == 10);
    assert(!msg.data.cfg.has_rgb);
    assert(msg.data.cfg.has_hold_ms && msg.data.cfg.hold_ms == 2500);

    const char *ping = "{\"t\":\"ping\",\"v\":1,\"ts\":1733100000}";
    assert(pk_protocol_parse_line(ping, strlen(ping), &msg));
    assert(msg.type == PK_MSG_PING);
    assert(msg.data.ping.has_ts && msg.data.ping.ts == 1733100000LL);

    // Unknown type & malformed lines
    const char *unk = "{\"t\":\"future_evt\",\"v\":1,\"foo\":[1,2,3]}";
    assert(pk_protocol_parse_line(unk, strlen(unk), &msg));
    assert(msg.type == PK_MSG_UNKNOWN);

    assert(!pk_protocol_parse_line("{bad", 4, &msg));
    assert(!pk_protocol_parse_line("{}", 2, &msg));
    assert(!pk_protocol_parse_line("{\"t\":\"gate\",\"v\":1}", 19, &msg)); // missing id

    // Formatters
    char out[256];
    size_t n = pk_format_hello(out, sizeof(out), "0.1.0", "waveshare-s3-1.47", "48:CA:43:A4:CB:D0");
    assert(n > 0 && out[n - 1] == '\n');
    assert(strstr(out, "\"t\":\"hello\"") != NULL);

    n = pk_format_btn_focus(out, sizeof(out));
    assert(strcmp(out, "{\"t\":\"btn\",\"v\":1,\"action\":\"focus\"}\n") == 0);

    n = pk_format_gate_resp(out, sizeof(out), "req_001", PK_GATE_APPROVE, 1020);
    assert(strcmp(out, "{\"t\":\"gate_resp\",\"v\":1,\"id\":\"req_001\",\"decision\":\"approve\",\"hold_ms\":1020}\n") == 0);

    n = pk_format_pong(out, sizeof(out), 1733100000LL, 60);
    assert(strcmp(out, "{\"t\":\"pong\",\"v\":1,\"ts\":1733100000,\"fps\":60}\n") == 0);
}

static void test_ecg_waveform_and_phosphor_engine(void)
{
    float p_wave = ecg_sample_pqrst(0.150f, 1.0f, PK_STATE_RUNNING);
    float q_dip  = ecg_sample_pqrst(0.262f, 1.0f, PK_STATE_RUNNING);
    float r_peak = ecg_sample_pqrst(0.295f, 1.0f, PK_STATE_RUNNING);
    float s_dip  = ecg_sample_pqrst(0.326f, 1.0f, PK_STATE_RUNNING);
    float t_wave = ecg_sample_pqrst(0.535f, 1.0f, PK_STATE_RUNNING);

    assert(p_wave > 0.05f && p_wave < 0.25f);
    assert(q_dip < -0.05f);
    assert(r_peak > 0.85f);
    assert(s_dip < -0.15f);
    assert(t_wave > 0.15f && t_wave < 0.40f);

    float r_frozen = ecg_sample_pqrst(0.295f, 1.0f, PK_STATE_FROZEN);
    assert(r_frozen < r_peak * 0.25f);

    ecg_engine_t *eng = (ecg_engine_t *)calloc(1, sizeof(ecg_engine_t));
    assert(eng != NULL);
    uint8_t *trail = calloc(ECG_SCOPE_W * ECG_SCOPE_H, 1);
    assert(trail);
    ecg_engine_init(eng, trail, ECG_SCOPE_H);

    uint16_t *scope_buf = (uint16_t *)calloc(ECG_SCOPE_W * ECG_SCOPE_H, sizeof(uint16_t));
    assert(scope_buf != NULL);

    pk_rgb8_t emerald = {0x10, 0xB9, 0x81};
    bool saw_r_flash = false;
    int hx = 0, hy = 0;
    for (int f = 0; f < 120; f++) {
        ecg_engine_step(eng, 1.0f / 60.0f, 90, 0.9f, PK_STATE_RUNNING, emerald, false, 0, 0, &hx, &hy);
        if (eng->r_flash > 0.8f) {
            saw_r_flash = true;
        }
    }
    assert(saw_r_flash);
    assert(hx >= 0 && hx < ECG_SCOPE_W);
    assert(hy >= 0 && hy < ECG_SCOPE_H);

    ecg_engine_composite(eng, scope_buf, hx, hy, true);
    assert(scope_buf[hy * ECG_SCOPE_W + hx] == 0xFFFF);
    assert(scope_buf[hy * ECG_SCOPE_W + hx + 2] == pk_rgb565(emerald.r, emerald.g, emerald.b));
    assert(scope_buf[0] == pk_rgb565(12, 22, 28));
    assert(scope_buf[8 * ECG_SCOPE_W + 1] == pk_rgb565(6, 12, 16));
    assert(scope_buf[ECG_SCOPE_W + 1] == pk_rgb565(0, 0, 0));
    assert(eng->phosphor_lut[0] == pk_rgb565(0, 0, 0));
    ecg_engine_composite(eng, scope_buf, 0, 0, true);
    assert(scope_buf[0] == 0xFFFF);
    ecg_engine_composite(eng, scope_buf, ECG_SCOPE_W - 1, ECG_SCOPE_H - 1, true);
    assert(scope_buf[ECG_SCOPE_W * ECG_SCOPE_H - 1] == 0xFFFF);

    free(scope_buf);
    free(trail);
    free(eng);
}

static void test_button_and_gate_safety_sm(void)
{
    button_sm_t sm;
    button_sm_init(&sm);
    button_event_t evt;
    float prog = 0.0f;

    // 1. Short bounce (<25ms) ignored
    assert(!button_sm_step(&sm, true, 10, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, false, 20, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, false, 60, 25, false, 1000, &evt, &prog));

    // 2. Normal short press emits focus on release
    assert(!button_sm_step(&sm, true, 100, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 130, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, false, 160, 25, false, 1000, &evt, &prog));
    assert(button_sm_step(&sm, false, 185, 25, false, 1000, &evt, &prog));
    assert(evt.type == BTN_EVT_SHORT_FOCUS);

    // 3. Anti-accidental-press: button held BEFORE Gate arrives cannot approve it
    assert(!button_sm_step(&sm, true, 200, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 230, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 250, 25, true, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 1500, 25, true, 1000, &evt, &prog));
    assert(prog == 0.0f);
    // Release stale hold -> ignored cleanly
    assert(!button_sm_step(&sm, false, 1520, 25, true, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, false, 1550, 25, true, 1000, &evt, &prog));

    // 4. Fresh short tap in Gate mode -> DENY
    assert(!button_sm_step(&sm, true, 1600, 25, true, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 1630, 25, true, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 1800, 25, true, 1000, &evt, &prog));
    assert(prog > 0.15f && prog < 0.25f);
    assert(!button_sm_step(&sm, false, 1820, 25, true, 1000, &evt, &prog));
    assert(button_sm_step(&sm, false, 1850, 25, true, 1000, &evt, &prog));
    assert(evt.type == BTN_EVT_GATE_DENY);

    // 5. Fresh full hold >= 1000ms -> APPROVE immediately, release does not trigger focus
    assert(!button_sm_step(&sm, true, 2000, 25, true, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 2030, 25, true, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, true, 2600, 25, true, 1000, &evt, &prog));
    assert(prog > 0.5f && prog < 0.7f);
    assert(button_sm_step(&sm, true, 3035, 25, true, 1000, &evt, &prog));
    assert(evt.type == BTN_EVT_GATE_APPROVE);
    assert(evt.hold_ms >= 1000);
    // Gate closes while user still has finger on button -> releasing must not fire focus
    assert(!button_sm_step(&sm, true, 3050, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, false, 3100, 25, false, 1000, &evt, &prog));
    assert(!button_sm_step(&sm, false, 3130, 25, false, 1000, &evt, &prog));
}

static void test_ui_renderer_dirty_bands_and_gate(void)
{
    ui_renderer_t *ui = (ui_renderer_t *)calloc(1, sizeof(ui_renderer_t));
    uint16_t *fb = (uint16_t *)calloc(LCD_WIDTH * LCD_HEIGHT, sizeof(uint16_t));
    assert(ui && fb);
    ui_renderer_init(ui);

    ui_view_state_t view;
    memset(&view, 0, sizeof(view));
    snprintf(view.agent, sizeof(view.agent), "PULSEKEY");
    view.state = PK_STATE_IDLE;
    view.bpm = 62;
    view.amp = 0.65f;
    view.color = (pk_rgb8_t){0x38, 0xBD, 0xF8};
    snprintf(view.msg, sizeof(view.msg), "STANDBY");
    view.online = false;

    int y0 = -1, y1 = -1;
    // Frame 1: full screen dirty (0..172)
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 16, &y0, &y1);
    assert(y0 == 0 && y1 == LCD_HEIGHT);

    // Frame 2: steady-state ECG -> only scope band dirty (24..128)
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 32, &y0, &y1);
    assert(y0 == UI_SCOPE_Y && y1 == UI_SCOPE_Y + UI_SCOPE_H);

    // Frame 3: enter Gate with full 32-char rule -> full screen dirty (0..172)
    view.gate_active = true;
    snprintf(view.gate_id, sizeof(view.gate_id), "req_001");
    memset(view.gate_agent, 'A', PK_MAX_AGENT_LEN);
    snprintf(view.gate_rule, sizeof(view.gate_rule), "12345678901234567890123456789012");
    memset(view.gate_cmd, 'W', PK_MAX_CMD_LEN);
    view.gate_remaining_ms = 300000;
    view.gate_hold_progress = 0.5f;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 48, &y0, &y1);
    assert(y0 == 0 && y1 == LCD_HEIGHT);
    assert(fb[0] == pk_rgb565(239, 68, 68));
    assert(fb[16 * LCD_WIDTH + 245] == pk_rgb565(185, 28, 28));
    assert(fb[140 * LCD_WIDTH + 20] == pk_rgb565(245, 158, 11));

    snprintf(view.gate_cmd, sizeof(view.gate_cmd), "git push --force origin main");
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 64, &y0, &y1);
    assert(fb[62 * LCD_WIDTH + 275] == pk_rgb565(24, 4, 8));
    assert(fb[85 * LCD_WIDTH + 21] == pk_rgb565(254, 226, 226));

    // Exit Gate -> full screen restored (0..172)
    view.gate_active = false;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 80, &y0, &y1);
    assert(y0 == 0 && y1 == LCD_HEIGHT);
    assert(fb[(UI_SCOPE_Y + 17) * LCD_WIDTH + 101] == pk_rgb565(0, 0, 0));

    free(fb);
    free(ui);
}

static void test_bottom_bar_summary_and_bpm(void)
{
    const struct {
        const char *msg;
        const char *summary;
        int scale;
    } cases[] = {
        {"RUN: swift test", "swift test", 2},
        {"WAIT: user", "user", 2},
        {"IDLE: no tasks", "no tasks", 2},
        {"ERR: timeout", "timeout", 2},
        {"FRZ: paused", "paused", 2},
        {"RUN: ", "", 2},
        {"RUN:swift test", "RUN:swift test", 2},
        {"log WAIT: user", "log WAIT: user", 2},
        {"RUN: gemini-4-hydrogen high", "gemini-4-hydrogen high", 1},
        {"ABCDEFGHIJKLMNOPQRSTUVWXYZ12", "ABCDEFGHIJKLMNOPQRSTUV...", 1},
    };
    ui_renderer_t *ui = calloc(1, sizeof(*ui));
    uint16_t *fb = calloc(LCD_WIDTH * LCD_HEIGHT, sizeof(*fb));
    uint16_t *expected = calloc(LCD_WIDTH * UI_BOT_BAR_H, sizeof(*expected));
    assert(ui && fb && expected);
    ui_renderer_init(ui);
    ui_view_state_t view = {.state = PK_STATE_RUNNING, .bpm = 118, .amp = 0.65f, .online = true};
    const uint16_t bg = pk_rgb565(4, 6, 9);
    const uint16_t text = pk_rgb565(203, 213, 225);
    const uint16_t accent = pk_rgb565(52, 211, 153);
    const int bpm_edge = LCD_WIDTH - 8;

    int y0, y1;
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        snprintf(view.msg, sizeof(view.msg), "%s", cases[i].msg);
        ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, (uint32_t)i * 16, &y0, &y1);
        assert(y1 == LCD_HEIGHT);
        for (int px = 0; px < LCD_WIDTH * UI_BOT_BAR_H; px++) expected[px] = bg;
        int scale = cases[i].scale;
        font_draw_text(expected, LCD_WIDTH, UI_BOT_BAR_H, 76, UI_BOT_BAR_H / 2 - 7 * scale / 2,
                       cases[i].summary, text, scale, scale == 2 ? 1 : 2);
        font_draw_text(expected, LCD_WIDTH, UI_BOT_BAR_H, bpm_edge - font_measure_text("118", 3, 2),
                       UI_BOT_BAR_H / 2 - 10, "118", accent, 3, 2);
        for (int row = 1; row < UI_BOT_BAR_H; row++) {
            int start = row * LCD_WIDTH + 64;
            assert(memcmp(fb + UI_BOT_BAR_Y * LCD_WIDTH + start, expected + start,
                          (LCD_WIDTH - 64) * sizeof(*fb)) == 0);
        }
    }

    // BPM-only updates repaint the footer and clear digits when the value gets shorter.
    view.bpm = 45;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 176, &y0, &y1);
    assert(y0 == UI_SCOPE_Y && y1 == LCD_HEIGHT);
    for (int row = 1; row < UI_BOT_BAR_H; row++) {
        for (int x = bpm_edge - font_measure_text("118", 3, 2);
             x < bpm_edge - font_measure_text("45", 3, 2); x++) {
            assert(fb[(UI_BOT_BAR_Y + row) * LCD_WIDTH + x] == bg);
        }
    }
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 192, &y0, &y1);
    assert(y0 == UI_SCOPE_Y && y1 == UI_BOT_BAR_Y);

    free(expected);
    free(fb);
    free(ui);
}

static void test_multi_lane_scope_and_peak_color(void)
{
    ui_renderer_t *ui = calloc(1, sizeof(*ui));
    uint16_t *guarded = calloc(LCD_WIDTH * (LCD_HEIGHT + 2), sizeof(*guarded));
    assert(ui && guarded);
    uint16_t *fb = guarded + LCD_WIDTH;
    uint16_t *after = fb + LCD_WIDTH * LCD_HEIGHT;
    for (int x = 0; x < LCD_WIDTH; x++) guarded[x] = after[x] = 0xABCD;
    ui_renderer_init(ui);
    ui_view_state_t view = {
        .online = true, .bpm = 55, .amp = 0.35f, .color = {56, 189, 248},
        .has_ecg_ms = true, .ecg_ms = 150, .ecg_received_ms = 1000,
        .lane_count = 2,
        .lanes = {
            {.tag = "HYD-H", .color = {0, 229, 255}, .bpm = 118, .amp = 0.88f, .state = PK_STATE_RUNNING},
            {.tag = "SOL-H", .color = {16, 185, 129}, .bpm = 106, .amp = 0.76f, .state = PK_STATE_RUNNING},
            {.tag = "AGY", .color = {168, 85, 247}, .bpm = 130, .amp = 0.93f, .state = PK_STATE_RUNNING}
        }
    };
    int y0, y1;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1000, &y0, &y1);
    assert(ui->rgb_color.g == 229 && ui->rgb_flash > 0.99f);
    assert(ui->ecg[0].height == 52 && ui->ecg[1].height == 52);
    assert(ui->ecg[0].prev_px == 14 && ui->ecg[1].prev_px == 14);
    uint16_t separator = pk_rgb565(16, 26, 34);
    assert(fb[(UI_SCOPE_Y + 52) * LCD_WIDTH] == separator);
    assert(fb[(UI_SCOPE_Y + 52) * LCD_WIDTH + 4] == pk_rgb565(0, 0, 0));
    assert(fb[(UI_SCOPE_Y + 17) * LCD_WIDTH + 101] == pk_rgb565(0, 0, 0));
    assert(fb[(UI_SCOPE_Y + 52 + 17) * LCD_WIDTH + 101] == pk_rgb565(0, 0, 0));
    uint16_t top = fb[(UI_SCOPE_Y - 1) * LCD_WIDTH];
    uint16_t bottom = fb[(UI_SCOPE_Y + UI_SCOPE_H) * LCD_WIDTH];

    view.lanes[0].bpm = 137;
    view.phase_count = 2;
    view.phase[0] = 57150;
    view.phase[1] = 20000;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1000, &y0, &y1);
    assert(ui->rgb_color.g == 229 && ui->rgb_flash > 0.99f);
    view.phase_count = 0;
    view.lanes[0].bpm = 118;

    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1395, &y0, &y1);
    assert(ui->rgb_color.g == 185 && ui->rgb_flash > 0.98f);

    view.lane_count = 3;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1410, &y0, &y1);
    for (int i = 0; i < 3; i++) {
        assert(ui->ecg[i].height == 34);
        assert(ui->ecg[i].prev_py >= 4 && ui->ecg[i].prev_py < 30);
        assert(ui->ecg[i].trail == ui->phosphor + i * 35 * ECG_SCOPE_W);
        assert(fb[(UI_SCOPE_Y + i * 35 + 17) * LCD_WIDTH + 101] == pk_rgb565(0, 0, 0));
    }
    assert(fb[(UI_SCOPE_Y + 34) * LCD_WIDTH] == separator);
    assert(fb[(UI_SCOPE_Y + 69) * LCD_WIDTH] == separator);
    assert(y0 == UI_SCOPE_Y && y1 == UI_SCOPE_Y + UI_SCOPE_H);
    assert(fb[(UI_SCOPE_Y - 1) * LCD_WIDTH] == top);
    assert(fb[(UI_SCOPE_Y + UI_SCOPE_H) * LCD_WIDTH] == bottom);

    view.lane_count = 1;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1426, &y0, &y1);
    assert(ui->ecg[0].height == 104 && ui->ecg[0].lut_color.g == 229);
    view.lane_count = 0;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1442, &y0, &y1);
    assert(ui->ecg[0].height == 104 && ui->ecg[0].lut_color.g == 189);
    assert(sizeof(*ui) < ECG_SCOPE_W * ECG_SCOPE_H + 3000);
    for (int x = 0; x < LCD_WIDTH; x++) assert(guarded[x] == 0xABCD && after[x] == 0xABCD);
    free(guarded);
    free(ui);
}

static void test_session_hello_timeout_and_reconnect(void)
{
    pk_session_sm_t sm;
    pk_session_sm_init(&sm);

    // Disconnected -> no hello
    assert(!pk_session_sm_should_send_hello(&sm, false, 100, HELLO_RETRY_INTERVAL_MS));

    // USB connect rising edge -> immediate hello
    assert(pk_session_sm_should_send_hello(&sm, true, 200, HELLO_RETRY_INTERVAL_MS));
    assert(!pk_session_sm_should_send_hello(&sm, true, 1000, HELLO_RETRY_INTERVAL_MS));

    // Before host message arrives, retry every 2000ms
    assert(pk_session_sm_should_send_hello(&sm, true, 2200, HELLO_RETRY_INTERVAL_MS));

    // Receive pulse -> marks handshaken + online, stops periodic hello
    assert(!pk_session_sm_on_host_msg(&sm, false, true, 2500));
    assert(sm.ever_received_host_msg && sm.online);
    assert(!pk_session_sm_should_send_hello(&sm, true, 5000, HELLO_RETRY_INTERVAL_MS));

    // Before timeout -> still online
    assert(!pk_session_sm_check_timeout(&sm, 7400, HOST_TELEMETRY_TIMEOUT_MS));
    assert(sm.online && sm.ever_received_host_msg);

    // At >=5000ms without pulse -> timeout resets BOTH online and ever_received_host_msg
    assert(pk_session_sm_check_timeout(&sm, 7500, HOST_TELEMETRY_TIMEOUT_MS));
    assert(!sm.online && !sm.ever_received_host_msg);

    // Periodic hello automatically resumes after timeout!
    assert(pk_session_sm_should_send_hello(&sm, true, 7600, HELLO_RETRY_INTERVAL_MS));

    // Host app restart sending ping -> always triggers hello alongside pong
    assert(pk_session_sm_on_host_msg(&sm, true, false, 7700));
    assert(sm.ever_received_host_msg);
}

int main(void)
{
    test_protocol_pulse_and_clamping();
    test_protocol_lanes();
    test_protocol_gate_cfg_ping_and_rejects();
    test_ecg_waveform_and_phosphor_engine();
    test_button_and_gate_safety_sm();
    test_ui_renderer_dirty_bands_and_gate();
    test_bottom_bar_summary_and_bpm();
    test_multi_lane_scope_and_peak_color();
    test_session_hello_timeout_and_reconnect();
    printf("ALL C FIRMWARE UNIT TESTS PASSED\n");
    return 0;
}
