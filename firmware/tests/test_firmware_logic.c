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
    assert(!msg.data.cfg.has_welcome);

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

static pk_cfg_msg_t parse_cfg_vector(const char *line)
{
    pk_host_msg_t msg;
    assert(pk_protocol_parse_line(line, strlen(line), &msg));
    assert(msg.type == PK_MSG_CFG);
    return msg.data.cfg;
}

static void test_protocol_welcome(void)
{
    pk_cfg_msg_t cfg = parse_cfg_vector("{\"welcome\":\"Hello Wendy, Welcome back\",\"t\":\"cfg\"}");
    assert(cfg.has_welcome && strcmp(cfg.welcome, "Hello Wendy, Welcome back") == 0);
    cfg = parse_cfg_vector("{\"t\":\"cfg\",\"welcome\":\"\"}");
    assert(cfg.has_welcome && cfg.welcome[0] == '\0');
    cfg = parse_cfg_vector("{\"t\":\"cfg\",\"welcome\":\"01234567890123456789012345678901234567890123456789\"}");
    assert(cfg.has_welcome && strcmp(cfg.welcome, "012345678901234567890123456789012345678901234567") == 0);
    cfg = parse_cfg_vector("{\"t\":\"cfg\",\"welcome\":\"a\\r\\n\\t\\b\\f\\u0000\\u001f"
                           "\x7f" "\xe4\xb8\xad" "\\u4e2d\\ud83d\\udc1f\\u0020\\u0042\"}");
    assert(cfg.has_welcome && strcmp(cfg.welcome, "a B") == 0);
    cfg = parse_cfg_vector("{\"t\":\"cfg\",\"welcome\":{\"nested\":\"ignore\"},\"rgb\":false}");
    assert(!cfg.has_welcome && cfg.has_rgb && !cfg.rgb);

    const char *gate = "{\"t\":\"gate\",\"id\":\"boot-interrupt\"}";
    pk_host_msg_t msg;
    assert(pk_protocol_parse_line(gate, strlen(gate), &msg) && msg.type == PK_MSG_GATE);
    assert(strcmp(msg.data.gate.agent, "Agent") == 0);
    assert(strcmp(msg.data.gate.rule, "confirm") == 0);
}

static void test_ecg_waveform_and_phosphor_engine(void)
{
    assert(ECG_SCOPE_W == 244 && ECG_SCOPE_H == 148);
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

    ecg_engine_composite(eng, scope_buf, ECG_SCOPE_W, hx);
    ecg_engine_draw_head(eng, scope_buf, ECG_SCOPE_W, hx, hy);
    assert(scope_buf[hy * ECG_SCOPE_W + hx] == 0xFFFF);
    for (int y = 0; y < ECG_SCOPE_H; y++) {
        for (int d = 1; d <= ECG_ERASE_W; d++) {
            assert(scope_buf[y * ECG_SCOPE_W + (hx + d) % ECG_SCOPE_W] == 0);
        }
    }

    memset(trail, 0, ECG_SCOPE_W * ECG_SCOPE_H);
    trail[16 * ECG_SCOPE_W + 100] = trail[17 * ECG_SCOPE_W + 100] = 192;
    ecg_engine_composite(eng, scope_buf, ECG_SCOPE_W, 30);
    ecg_engine_draw_head(eng, scope_buf, ECG_SCOPE_W, 30, 20);
    assert(scope_buf[20 * ECG_SCOPE_W + 30] == 0xFFFF);
    assert(scope_buf[20 * ECG_SCOPE_W + 28] == pk_rgb565(emerald.r, emerald.g, emerald.b));
    assert(scope_buf[ECG_SCOPE_W + 3] != 0 && scope_buf[ECG_SCOPE_W + 20] == 0);
    assert(scope_buf[20 * ECG_SCOPE_W + 1] == 0);
    assert(scope_buf[20 * ECG_SCOPE_W + ECG_SCOPE_W / 2] != 0);
    assert(scope_buf[ECG_SCOPE_H / 2 * ECG_SCOPE_W + 80] != 0);
    assert(scope_buf[(ECG_SCOPE_H / 2 + 1) * ECG_SCOPE_W + 82] != 0);
    assert(scope_buf[16 * ECG_SCOPE_W + 100] == pk_rgb565(16, 185, 129));
    assert(scope_buf[17 * ECG_SCOPE_W + 100] == pk_rgb565(14, 167, 116));
    ecg_engine_composite(eng, scope_buf, ECG_SCOPE_W, 0);
    ecg_engine_draw_head(eng, scope_buf, ECG_SCOPE_W, 0, 0);
    assert(scope_buf[0] == 0xFFFF);
    ecg_engine_composite(eng, scope_buf, ECG_SCOPE_W, ECG_SCOPE_W - 1);
    ecg_engine_draw_head(eng, scope_buf, ECG_SCOPE_W, ECG_SCOPE_W - 1, ECG_SCOPE_H - 1);
    assert(scope_buf[ECG_SCOPE_W * ECG_SCOPE_H - 1] == 0xFFFF);
    for (int y = 0; y < ECG_SCOPE_H; y++) {
        for (int x = 0; x < ECG_ERASE_W; x++) assert(scope_buf[y * ECG_SCOPE_W + x] == 0);
    }

    // A host clock jump must erase ahead of the new cursor, including at the edge.
    memset(trail, 192, ECG_SCOPE_W * ECG_SCOPE_H);
    ecg_engine_step(eng, 1.0f / 60.0f, 90, 1.0f, PK_STATE_RUNNING, emerald, true, 3300, 0, &hx, &hy);
    assert(hx > ECG_SCOPE_W - ECG_ERASE_W && hx < ECG_SCOPE_W);
    for (int y = 0; y < ECG_SCOPE_H; y++) {
        for (int d = 1; d <= ECG_ERASE_W; d++) assert(trail[y * ECG_SCOPE_W + (hx + d) % ECG_SCOPE_W] == 0);
    }
    assert(trail[29] != 0);

    // The upstroke covers the intervening rows with fractional edge coverage.
    ecg_engine_init(eng, trail, ECG_SCOPE_H);
    int prev_x, prev_y;
    ecg_engine_step(eng, 1.0f / 60.0f, 180, 1.0f, PK_STATE_RUNNING, emerald, true, 83, 0, &prev_x, &prev_y);
    ecg_engine_step(eng, 1.0f / 60.0f, 180, 1.0f, PK_STATE_RUNNING, emerald, true, 98, 0, &hx, &hy);
    assert(hx == prev_x + 1 && prev_y - hy > 40);
    int mid = (hy + prev_y) / 2;
    assert(trail[mid * ECG_SCOPE_W + prev_x] > 0 && trail[mid * ECG_SCOPE_W + hx] > 0);

    free(scope_buf);
    free(trail);
    free(eng);
}

static void test_physiological_variation(void)
{
    float base_peak = ecg_sample_pqrst(0.295f, 1.0f, PK_STATE_RUNNING);
    float lo = base_peak, hi = base_peak;
    for (uint32_t beat = 0; beat < 128; beat++) {
        float peak = ecg_sample_physiological(0.295f, 1.0f, 58, PK_STATE_RUNNING, beat, 0);
        assert(fabsf(peak / base_peak - 1.0f) <= 0.036f);
        lo = fminf(lo, peak);
        hi = fmaxf(hi, peak);
    }
    assert(hi - lo > 0.06f);

    float up = ecg_sample_physiological(0.85f, 1.0f, 58, PK_STATE_IDLE, 0, 2000);
    float down = ecg_sample_physiological(0.85f, 1.0f, 58, PK_STATE_IDLE, 0, 6000);
    float swing_pixels = (up - down) * ECG_SCOPE_H * 0.45f;
    assert(swing_pixels > 3.5f && swing_pixels < 4.0f);
    bool saw_noise = false;
    for (uint32_t ms = 0; ms < 8000; ms += 7) {
        float baseline = ecg_sample_physiological(0.85f, 0.65f, 109, PK_STATE_RUNNING, 14, ms);
        float loaded = ecg_sample_physiological(0.85f, 0.65f, 110, PK_STATE_RUNNING, 14, ms);
        float error = ecg_sample_physiological(0.85f, 0.65f, 58, PK_STATE_ERROR, 14, ms);
        assert(error == loaded && fabsf(loaded - baseline) <= 0.0141f);
        if (fabsf(loaded - baseline) > 0.009f) saw_noise = true;
        for (int phase = 0; phase < 100; phase++) {
            float sample = ecg_sample_physiological(phase / 100.0f, 1.0f, 180, PK_STATE_ERROR, ms / 20, ms);
            assert(sample > -0.36f && sample < 1.08f);
        }
    }
    assert(saw_noise);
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

static bool region_is(display_region_t r, int x, int y, int w, int h)
{
    return r.x == x && r.y == y && r.w == w && r.h == h;
}

static size_t render_to_panel(ui_renderer_t *ui, uint16_t *fb, uint16_t *panel,
                              const ui_view_state_t *view, uint32_t now, display_region_t *dirty)
{
    // A poisoned back buffer verifies that only pixels repainted in this frame are transferred.
    memset(fb, 0xA5, LCD_WIDTH * LCD_HEIGHT * sizeof(*fb));
    size_t count = ui_renderer_render(ui, fb, view, 1.0f / 60.0f, now, dirty);
    assert(count <= UI_MAX_DIRTY_REGIONS);
    for (size_t i = 0; i < count; i++) {
        display_region_t r = dirty[i];
        assert(r.x >= 0 && r.y >= 0 && r.w > 0 && r.h > 0);
        assert(r.x + r.w <= LCD_WIDTH && r.y + r.h <= LCD_HEIGHT);
        for (int y = r.y; y < r.y + r.h; y++) {
            for (int x = r.x; x < r.x + r.w; x++) {
                int pixel = y * LCD_WIDTH + x;
                assert(fb[pixel] != 0xA5A5);
                panel[pixel] = fb[pixel];
            }
        }
    }
    return count;
}

static void test_welcome_transition(void)
{
    const size_t pixels = LCD_WIDTH * LCD_HEIGHT;
    ui_renderer_t *ui = calloc(1, sizeof(*ui));
    uint16_t *fb = calloc(pixels, sizeof(*fb));
    uint16_t *panel = calloc(pixels, sizeof(*panel));
    uint16_t *scope = calloc(pixels, sizeof(*scope));
    assert(ui && fb && panel && scope);
    display_region_t dirty[UI_MAX_DIRTY_REGIONS];
    ui_view_state_t view = {
        .agent = "PULSEKEY", .bpm = STANDBY_BPM, .amp = 0.65f,
        .color = {56, 189, 248}, .msg = "STANDBY",
    };

    ui_renderer_init(ui);
    assert(render_to_panel(ui, fb, scope, &view, 2000, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(scope[25 * LCD_WIDTH + UI_SIDEBAR_X] == pk_rgb565(14, 37, 45));

    strcpy(view.boot_welcome, "Hello Wendy, Welcome back");
    ui_renderer_init(ui);
    assert(render_to_panel(ui, fb, panel, &view, 200, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(panel[12 * LCD_WIDTH + 12] == pk_rgb565(16, 52, 51));
    assert(render_to_panel(ui, fb, panel, &view, 1999, dirty) == 0);
    assert(render_to_panel(ui, fb, panel, &view, 2000, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(memcmp(panel, scope, pixels * sizeof(*panel)) == 0);
    assert(render_to_panel(ui, fb, panel, &view, 2016, dirty) == 1);
    assert(region_is(dirty[0], 0, UI_SCOPE_Y, UI_SCOPE_W, UI_SCOPE_H));

    ui_renderer_init(ui);
    assert(render_to_panel(ui, fb, panel, &view, 1000, dirty) == 1);
    view.gate_active = true;
    view.gate_remaining_ms = 30000;
    assert(render_to_panel(ui, fb, panel, &view, 1016, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(panel[16 * LCD_WIDTH + 245] == pk_rgb565(185, 28, 28));
    view.gate_active = false;
    assert(render_to_panel(ui, fb, panel, &view, 2000, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(memcmp(panel, scope, pixels * sizeof(*panel)) == 0);
    free(scope);
    free(panel);
    free(fb);
    free(ui);
}

static void test_ui_renderer_dirty_regions_and_gate(void)
{
    ui_renderer_t *ui = calloc(1, sizeof(*ui));
    uint16_t *fb = calloc(LCD_WIDTH * LCD_HEIGHT, sizeof(*fb));
    uint16_t *panel = calloc(LCD_WIDTH * LCD_HEIGHT, sizeof(*panel));
    assert(ui && fb && panel);
    ui_renderer_init(ui);

    ui_view_state_t view = {
        .agent = "PULSEKEY", .state = PK_STATE_IDLE, .bpm = STANDBY_BPM, .amp = 0.65f,
        .color = {56, 189, 248}, .msg = "STANDBY",
    };
    assert(view.bpm == 58);
    display_region_t dirty[UI_MAX_DIRTY_REGIONS];
    assert(render_to_panel(ui, fb, panel, &view, 16, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(panel[25 * LCD_WIDTH + 243] == 0);
    assert(panel[25 * LCD_WIDTH + UI_SIDEBAR_X] == pk_rgb565(14, 37, 45));
    assert(panel[25 * LCD_WIDTH + 319] == pk_rgb565(8, 12, 16));

    assert(render_to_panel(ui, fb, panel, &view, 32, dirty) == 1);
    assert(region_is(dirty[0], 0, 2, 244, 148));
    assert(fb[25 * LCD_WIDTH + 280] == 0xA5A5);

    view.gate_active = true;
    snprintf(view.gate_id, sizeof(view.gate_id), "req_001");
    memset(view.gate_agent, 'A', PK_MAX_AGENT_LEN);
    snprintf(view.gate_rule, sizeof(view.gate_rule), "12345678901234567890123456789012");
    memset(view.gate_cmd, 'W', PK_MAX_CMD_LEN);
    view.gate_remaining_ms = 300000;
    view.gate_hold_progress = 0.5f;
    assert(render_to_panel(ui, fb, panel, &view, 48, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(panel[0] == pk_rgb565(239, 68, 68));
    assert(panel[16 * LCD_WIDTH + 245] == pk_rgb565(185, 28, 28));
    assert(panel[140 * LCD_WIDTH + 20] == pk_rgb565(245, 158, 11));
    assert(panel[95 * LCD_WIDTH + 319] == pk_rgb565(239, 68, 68));
    assert(panel[LCD_WIDTH * LCD_HEIGHT - 1] == pk_rgb565(239, 68, 68));

    snprintf(view.gate_cmd, sizeof(view.gate_cmd), "git push --force origin main");
    render_to_panel(ui, fb, panel, &view, 64, dirty);
    assert(panel[62 * LCD_WIDTH + 275] == pk_rgb565(24, 4, 8));
    assert(panel[85 * LCD_WIDTH + 21] == pk_rgb565(254, 226, 226));

    assert(render_to_panel(ui, fb, panel, &view, 80, dirty) == 0);
    view.gate_hold_progress = 0.8f;
    assert(render_to_panel(ui, fb, panel, &view, 96, dirty) == 1);
    assert(region_is(dirty[0], 12, 126, 296, 34));
    assert(panel[140 * LCD_WIDTH + 20] == pk_rgb565(16, 185, 129));

    view.gate_remaining_ms -= 1000;
    view.gate_hold_progress = 0.9f;
    assert(render_to_panel(ui, fb, panel, &view, 144, dirty) == UI_MAX_DIRTY_REGIONS);
    assert(memcmp(panel, fb, LCD_WIDTH * LCD_HEIGHT * sizeof(*fb)) == 0);
    assert(panel[95 * LCD_WIDTH + 319] == pk_rgb565(153, 27, 27));

    view.gate_active = false;
    assert(render_to_panel(ui, fb, panel, &view, 160, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    assert(panel[(UI_SCOPE_Y + 17) * LCD_WIDTH + 101] == 0);
    assert(panel[25 * LCD_WIDTH + UI_SIDEBAR_X] == pk_rgb565(14, 37, 45));
    free(panel);
    free(fb);
    free(ui);
}

static void test_status_strip_and_bpm(void)
{
    const struct { const char *msg, *summary; } cases[] = {
        {"RUN: swift test", "swift test"},
        {"WAIT: user", "user"},
        {"IDLE: no tasks", "no tasks"},
        {"ERR: timeout", "timeout"},
        {"FRZ: paused", "paused"},
        {"RUN: ", ""},
        {"RUN:swift test", "swift test"},
        {"log WAIT: user", "log WAIT: user"},
        {"RUN: gemini-4-hydrogen high", "gemini-4-hydrogen high"},
        {"ABCDEFGHIJKLMNOPQRSTUVWXYZ12", "ABCDEFGHIJKLMNOPQRSTU..."},
    };
    ui_renderer_t *ui = calloc(1, sizeof(*ui));
    uint16_t *fb = calloc(LCD_WIDTH * LCD_HEIGHT, sizeof(*fb));
    uint16_t *panel = calloc(LCD_WIDTH * LCD_HEIGHT, sizeof(*panel));
    assert(ui && fb && panel);
    ui_renderer_init(ui);
    ui_view_state_t view = {
        .agent = "Codex", .state = PK_STATE_RUNNING, .bpm = 118, .amp = 0.65f, .online = true,
        .color = {56, 189, 248}, .dots = {PK_DOT_IDLE, PK_DOT_RUNNING, PK_DOT_WAITING, PK_DOT_ERROR},
    };
    const uint16_t bg = pk_rgb565(8, 12, 16);
    const uint16_t text = pk_rgb565(203, 213, 225);
    const uint16_t accent = pk_rgb565(56, 189, 248);
    display_region_t dirty[UI_MAX_DIRTY_REGIONS];
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        snprintf(view.msg, sizeof(view.msg), "%s", cases[i].msg);
        size_t count = render_to_panel(ui, fb, panel, &view, (uint32_t)i * 16, dirty);
        if (i > 0) {
            assert(count == 2);
            assert(region_is(dirty[1], 0, 150, 244, 22));
        }
        uint16_t expected[7 * LCD_WIDTH] = {0};
        font_draw_text(expected, LCD_WIDTH, 7, 90, 0, cases[i].summary, text, 1, 1);
        for (int row = 0; row < 7; row++) {
            int start = row * LCD_WIDTH + 90;
            assert(memcmp(panel + 158 * LCD_WIDTH + start, expected + start, (244 - 90) * sizeof(*fb)) == 0);
        }
    }

    assert(panel[23 * LCD_WIDTH + 266] == accent); // Leftmost digit of 118.
    assert(panel[18 * LCD_WIDTH + 303] == accent);
    assert(panel[50 * LCD_WIDTH + 303] == accent);
    assert(panel[128 * LCD_WIDTH + 264] == pk_rgb565(56, 189, 248));
    assert(panel[147 * LCD_WIDTH + 264] == pk_rgb565(239, 68, 68));
    uint16_t footer = panel[150 * LCD_WIDTH + 20];
    view.bpm = 45;
    assert(render_to_panel(ui, fb, panel, &view, 176, dirty) == 2);
    assert(region_is(dirty[1], 250, 17, 64, 49));
    assert(panel[23 * LCD_WIDTH + 266] == bg);
    assert(panel[50 * LCD_WIDTH + 303] == bg);
    assert(panel[150 * LCD_WIDTH + 20] == footer);
    assert(panel[128 * LCD_WIDTH + 264] == accent);
    assert(render_to_panel(ui, fb, panel, &view, 192, dirty) == 1);

    view.state = PK_STATE_ERROR;
    view.dots[4] = PK_DOT_RUNNING;
    snprintf(view.agent, sizeof(view.agent), "SixteenCharAgent");
    assert(render_to_panel(ui, fb, panel, &view, 208, dirty) == UI_MAX_DIRTY_REGIONS);
    assert(region_is(dirty[2], 250, 71, 64, 41));
    assert(region_is(dirty[3], 250, 120, 64, 36));
    assert(panel[23 * LCD_WIDTH + 276] == pk_rgb565(251, 65, 92));
    free(panel);
    free(fb);
    free(ui);
}

static ui_view_state_t scope_fixture(void)
{
    return (ui_view_state_t){
        .agent = "T3 Code", .msg = "RUN: build", .state = PK_STATE_RUNNING,
        .online = true, .bpm = 118, .amp = 0.35f, .color = {56, 189, 248},
        .dots = {PK_DOT_RUNNING, PK_DOT_RUNNING, PK_DOT_RUNNING, PK_DOT_WAITING, PK_DOT_IDLE},
        .has_ecg_ms = true, .ecg_ms = 150, .ecg_received_ms = 1000, .lane_count = 2,
        .lanes = {
            {.tag = "HYD-H", .color = {0, 229, 255}, .bpm = 118, .amp = 0.88f, .state = PK_STATE_RUNNING},
            {.tag = "SOL-H", .color = {16, 185, 129}, .bpm = 106, .amp = 0.76f, .state = PK_STATE_RUNNING},
            {.tag = "AGY", .color = {168, 85, 247}, .bpm = 130, .amp = 0.93f, .state = PK_STATE_RUNNING}
        }
    };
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
    ui_view_state_t view = scope_fixture();
    display_region_t dirty[UI_MAX_DIRTY_REGIONS];
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1000, dirty);
    assert(ui->rgb_color.g == 229 && ui->rgb_flash > 0.99f);
    assert(ui->ecg[0].height == 73 && ui->ecg[1].height == 74);
    assert(ui->ecg[0].prev_px == 10 && ui->ecg[1].prev_px == 10);
    assert(fabsf(ui->ecg[0].phase - 0.295f) < 0.00001f);
    uint16_t separator = pk_rgb565(14, 37, 45);
    assert(fb[(UI_SCOPE_Y + 73) * LCD_WIDTH] == separator);
    assert(fb[(UI_SCOPE_Y + 73) * LCD_WIDTH + 4] == 0);

    view.lanes[0].bpm = 137;
    view.phase_count = 2;
    view.phase[0] = 57150;
    view.phase[1] = 20000;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1000, dirty);
    assert(ui->rgb_color.g == 229 && ui->rgb_flash > 0.99f);
    assert(fabsf(ui->ecg[0].phase - 0.295f) < 0.00001f);
    view.phase_count = 0;
    view.lanes[0].bpm = 118;

    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1395, dirty);
    assert(ui->rgb_color.g == 185 && ui->rgb_flash > 0.98f);

    view.lane_count = 3;
    assert(ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1410, dirty) == 1);
    assert(region_is(dirty[0], 0, 2, 244, 148));
    const int offsets[] = {0, 49, 99};
    const int heights[] = {48, 49, 49};
    for (int i = 0; i < 3; i++) {
        assert(ui->ecg[i].height == heights[i]);
        assert(ui->ecg[i].trail == ui->phosphor + offsets[i] * ECG_SCOPE_W);
        assert(fb[(UI_SCOPE_Y + offsets[i] + 3) * LCD_WIDTH + 5] != 0);
        assert(fb[(UI_SCOPE_Y + offsets[i] + 17) * LCD_WIDTH + 101] == 0);
    }
    assert(fb[(UI_SCOPE_Y + 48) * LCD_WIDTH] == separator);
    assert(fb[(UI_SCOPE_Y + 98) * LCD_WIDTH] == separator);

    view.ecg_ms = PK_ECG_CLOCK_PERIOD_MS - 1;
    view.ecg_received_ms = 2000;
    view.phase_count = 3;
    view.phase[0] = 17700;
    view.phase[1] = 18000;
    view.phase[2] = 18100;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 2000, dirty);
    float phase_before_wrap = ui->ecg[0].phase;
    int x = ui->ecg[0].prev_px;
    assert(x == ECG_SCOPE_W - 1);
    for (int y = 0; y < heights[0]; y++) {
        for (int d = 1; d <= ECG_ERASE_W; d++) {
            if (y >= 3 && y < 14 && d - 1 >= 5) continue; // Fixed track label.
            assert(fb[(UI_SCOPE_Y + y) * LCD_WIDTH + (x + d) % ECG_SCOPE_W] == 0);
        }
    }
    assert(fb[(UI_SCOPE_Y + 3) * LCD_WIDTH + 5] == pk_rgb565(0, 229, 255));
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 2001, dirty);
    assert(ui->ecg[0].prev_px == 0);
    assert(fabsf(ui->ecg[0].phase - phase_before_wrap - 118.0f / 60000.0f) < 0.00001f);

    view.lane_count = 1;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 2017, dirty);
    assert(ui->ecg[0].height == ECG_SCOPE_H && ui->ecg[0].lut_color.g == 229);
    view.lane_count = 0;
    ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 2033, dirty);
    assert(ui->ecg[0].height == ECG_SCOPE_H && ui->ecg[0].lut_color.g == 189);
    assert(sizeof(*ui) < 40U * 1024);
    for (int x_guard = 0; x_guard < LCD_WIDTH; x_guard++) assert(guarded[x_guard] == 0xABCD && after[x_guard] == 0xABCD);
    free(guarded);
    free(ui);
}

static int write_scope_fixture(void)
{
    ui_renderer_t *ui = calloc(1, sizeof(*ui));
    uint16_t *fb = calloc(LCD_WIDTH * LCD_HEIGHT, sizeof(*fb));
    assert(ui && fb);
    ui_renderer_init(ui);
    ui_view_state_t view = scope_fixture();
    view.lane_count = 3;
    display_region_t dirty[UI_MAX_DIRTY_REGIONS];
    for (int frame = 0; frame < 200; frame++) {
        ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1000 + frame * 1000 / 60, dirty);
    }
    size_t written = fwrite(fb, sizeof(*fb), LCD_WIDTH * LCD_HEIGHT, stdout);
    free(fb);
    free(ui);
    return written == LCD_WIDTH * LCD_HEIGHT ? 0 : 1;
}

static int write_welcome_fixture(pk_cfg_msg_t cfg)
{
    const size_t pixels = LCD_WIDTH * LCD_HEIGHT;
    ui_renderer_t *ui = calloc(1, sizeof(*ui));
    uint16_t *fb = calloc(pixels, sizeof(*fb));
    assert(ui && fb && cfg.has_welcome);
    ui_renderer_init(ui);
    ui_view_state_t view = scope_fixture();
    memcpy(view.boot_welcome, cfg.welcome, sizeof(view.boot_welcome));
    display_region_t dirty[UI_MAX_DIRTY_REGIONS];
    assert(ui_renderer_render(ui, fb, &view, 1.0f / 60.0f, 1000, dirty) == 1);
    assert(region_is(dirty[0], 0, 0, LCD_WIDTH, LCD_HEIGHT));
    size_t written = fwrite(fb, sizeof(*fb), pixels, stdout);
    free(fb);
    free(ui);
    return written == pixels ? 0 : 1;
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

static void test_60fps_tick_cadence(void)
{
    assert(TARGET_FPS == 60);
    unsigned ticks = 0, remainder = 0;
    for (unsigned frame = 1; frame <= 600; frame++) {
        unsigned interval = frame_period_ticks(1000, &remainder);
        assert(interval == 16 || interval == 17);
        ticks += interval;
        assert(ticks == frame * 1000 / 60);
    }
    assert(ticks == 10000 && remainder == 0);
}

int main(int argc, char **argv)
{
    if (argc == 2 && strcmp(argv[1], "--scope-fixture") == 0) return write_scope_fixture();
    if (argc == 3 && strcmp(argv[1], "--welcome-fixture") == 0) {
        return write_welcome_fixture(parse_cfg_vector(argv[2]));
    }
    if (argc == 3 && strcmp(argv[1], "--cfg-welcome") == 0) {
        pk_cfg_msg_t cfg = parse_cfg_vector(argv[2]);
        puts(cfg.has_welcome ? cfg.welcome : "-absent-");
        return 0;
    }
    test_protocol_pulse_and_clamping();
    test_protocol_lanes();
    test_protocol_gate_cfg_ping_and_rejects();
    test_protocol_welcome();
    test_ecg_waveform_and_phosphor_engine();
    test_physiological_variation();
    test_button_and_gate_safety_sm();
    test_ui_renderer_dirty_regions_and_gate();
    test_welcome_transition();
    test_status_strip_and_bpm();
    test_multi_lane_scope_and_peak_color();
    test_session_hello_timeout_and_reconnect();
    test_60fps_tick_cadence();
    printf("ALL C FIRMWARE UNIT TESTS PASSED\n");
    return 0;
}
