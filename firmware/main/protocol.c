#include "protocol.h"

#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const char *p;
    const char *end;
} json_cursor_t;

static void skip_ws(json_cursor_t *c)
{
    while (c->p < c->end) {
        unsigned char ch = (unsigned char)*c->p;
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            c->p++;
        } else {
            break;
        }
    }
}

static bool expect_char(json_cursor_t *c, char ch)
{
    skip_ws(c);
    if (c->p < c->end && *c->p == ch) {
        c->p++;
        return true;
    }
    return false;
}

static int hex_val(char ch)
{
    if (ch >= '0' && ch <= '9') return ch - '0';
    if (ch >= 'a' && ch <= 'f') return 10 + (ch - 'a');
    if (ch >= 'A' && ch <= 'F') return 10 + (ch - 'A');
    return -1;
}

typedef enum {
    JSON_STRING_RAW,
    JSON_STRING_DISPLAY,
    JSON_STRING_PRINTABLE,
} json_string_mode_t;

static bool parse_json_string(json_cursor_t *c, char *out, size_t out_cap, json_string_mode_t mode)
{
    skip_ws(c);
    if (c->p >= c->end || *c->p != '"') {
        return false;
    }
    c->p++; // opening quote

    size_t idx = 0;
    while (c->p < c->end) {
        unsigned char ch = (unsigned char)*c->p++;
        if (ch == '"') {
            if (out && out_cap > 0) {
                out[idx] = '\0';
            }
            return true;
        }
        if (ch < 0x20) {
            return false; // unescaped control char
        }
        unsigned char decoded = ch;
        if (ch == '\\') {
            if (c->p >= c->end) {
                return false;
            }
            char esc = *c->p++;
            switch (esc) {
            case '"':  decoded = '"'; break;
            case '\\': decoded = '\\'; break;
            case '/':  decoded = '/'; break;
            case 'b':
            case 'f':
            case 'n':
            case 'r':
            case 't':  decoded = mode == JSON_STRING_PRINTABLE ? 0 : ' '; break;
            case 'u': {
                if (c->end - c->p < 4) {
                    return false;
                }
                int v = 0;
                for (int i = 0; i < 4; i++) {
                    int hv = hex_val(c->p[i]);
                    if (hv < 0) return false;
                    v = (v << 4) | hv;
                }
                c->p += 4;
                decoded = (v >= 0x20 && v <= 0x7E) ? (unsigned char)v :
                    (mode == JSON_STRING_PRINTABLE ? 0 : '?');
                break;
            }
            default:
                return false;
            }
        }
        if (out && out_cap > 0 && idx + 1 < out_cap) {
            if (mode == JSON_STRING_RAW || (decoded >= 0x20 && decoded <= 0x7E)) {
                out[idx++] = (char)decoded;
            } else if (mode == JSON_STRING_DISPLAY && (decoded & 0xC0) == 0xC0) {
                // Replace the start of a non-ASCII UTF-8 sequence and skip continuation bytes.
                out[idx++] = '?';
            }
        }
    }
    return false;
}

static bool parse_json_number_double(json_cursor_t *c, double *out)
{
    skip_ws(c);
    if (c->p >= c->end) {
        return false;
    }
    const char *start = c->p;
    if (*c->p == '-') {
        c->p++;
    }
    if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
        return false;
    }
    while (c->p < c->end && isdigit((unsigned char)*c->p)) {
        c->p++;
    }
    if (c->p < c->end && *c->p == '.') {
        c->p++;
        if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
            return false;
        }
        while (c->p < c->end && isdigit((unsigned char)*c->p)) {
            c->p++;
        }
    }
    if (c->p < c->end && (*c->p == 'e' || *c->p == 'E')) {
        c->p++;
        if (c->p < c->end && (*c->p == '+' || *c->p == '-')) {
            c->p++;
        }
        if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
            return false;
        }
        while (c->p < c->end && isdigit((unsigned char)*c->p)) {
            c->p++;
        }
    }

    size_t len = (size_t)(c->p - start);
    if (len == 0 || len >= 64) {
        return false;
    }
    char tmp[64];
    memcpy(tmp, start, len);
    tmp[len] = '\0';
    char *endptr = NULL;
    double val = strtod(tmp, &endptr);
    if (endptr != tmp + len || !isfinite(val)) {
        return false;
    }
    if (out) {
        *out = val;
    }
    return true;
}

static bool parse_json_int64(json_cursor_t *c, int64_t *out)
{
    skip_ws(c);
    if (c->p >= c->end) {
        return false;
    }
    const char *start = c->p;
    if (*c->p == '-') {
        c->p++;
    }
    if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
        return false;
    }
    while (c->p < c->end && isdigit((unsigned char)*c->p)) {
        c->p++;
    }
    // If fractional/exponent follows, fall back to double conversion
    if (c->p < c->end && (*c->p == '.' || *c->p == 'e' || *c->p == 'E')) {
        c->p = start;
        double d = 0.0;
        if (!parse_json_number_double(c, &d)) {
            return false;
        }
        if (out) {
            *out = (int64_t)llround(d);
        }
        return true;
    }
    size_t len = (size_t)(c->p - start);
    if (len == 0 || len >= 32) {
        return false;
    }
    char tmp[32];
    memcpy(tmp, start, len);
    tmp[len] = '\0';
    char *endptr = NULL;
    long long v = strtoll(tmp, &endptr, 10);
    if (endptr != tmp + len) {
        return false;
    }
    if (out) {
        *out = (int64_t)v;
    }
    return true;
}

static bool parse_json_bool(json_cursor_t *c, bool *out)
{
    skip_ws(c);
    if (c->end - c->p >= 4 && memcmp(c->p, "true", 4) == 0) {
        c->p += 4;
        if (out) *out = true;
        return true;
    }
    if (c->end - c->p >= 5 && memcmp(c->p, "false", 5) == 0) {
        c->p += 5;
        if (out) *out = false;
        return true;
    }
    return false;
}

static bool skip_json_value(json_cursor_t *c, int depth);

static bool skip_json_array(json_cursor_t *c, int depth)
{
    if (depth > 8 || !expect_char(c, '[')) {
        return false;
    }
    skip_ws(c);
    if (c->p < c->end && *c->p == ']') {
        c->p++;
        return true;
    }
    while (c->p < c->end) {
        if (!skip_json_value(c, depth + 1)) {
            return false;
        }
        skip_ws(c);
        if (c->p < c->end && *c->p == ',') {
            c->p++;
            continue;
        }
        if (c->p < c->end && *c->p == ']') {
            c->p++;
            return true;
        }
        return false;
    }
    return false;
}

static bool skip_json_object(json_cursor_t *c, int depth)
{
    if (depth > 8 || !expect_char(c, '{')) {
        return false;
    }
    skip_ws(c);
    if (c->p < c->end && *c->p == '}') {
        c->p++;
        return true;
    }
    while (c->p < c->end) {
        if (!parse_json_string(c, NULL, 0, JSON_STRING_RAW)) {
            return false;
        }
        if (!expect_char(c, ':')) {
            return false;
        }
        if (!skip_json_value(c, depth + 1)) {
            return false;
        }
        skip_ws(c);
        if (c->p < c->end && *c->p == ',') {
            c->p++;
            continue;
        }
        if (c->p < c->end && *c->p == '}') {
            c->p++;
            return true;
        }
        return false;
    }
    return false;
}

static bool skip_json_value(json_cursor_t *c, int depth)
{
    skip_ws(c);
    if (c->p >= c->end) {
        return false;
    }
    char ch = *c->p;
    if (ch == '"') {
        return parse_json_string(c, NULL, 0, JSON_STRING_RAW);
    }
    if (ch == '{') {
        return skip_json_object(c, depth);
    }
    if (ch == '[') {
        return skip_json_array(c, depth);
    }
    if (ch == 't' || ch == 'f') {
        return parse_json_bool(c, NULL);
    }
    if (c->end - c->p >= 4 && memcmp(c->p, "null", 4) == 0) {
        c->p += 4;
        return true;
    }
    return parse_json_number_double(c, NULL);
}

bool pk_parse_hex_color(const char *hex, pk_rgb8_t *out)
{
    if (!hex || !out || hex[0] != '#' || strlen(hex) != 7) {
        return false;
    }
    int r1 = hex_val(hex[1]);
    int r2 = hex_val(hex[2]);
    int g1 = hex_val(hex[3]);
    int g2 = hex_val(hex[4]);
    int b1 = hex_val(hex[5]);
    int b2 = hex_val(hex[6]);
    if (r1 < 0 || r2 < 0 || g1 < 0 || g2 < 0 || b1 < 0 || b2 < 0) {
        return false;
    }
    out->r = (uint8_t)((r1 << 4) | r2);
    out->g = (uint8_t)((g1 << 4) | g2);
    out->b = (uint8_t)((b1 << 4) | b2);
    return true;
}

static pk_agent_state_t parse_agent_state(const char *s)
{
    if (strcmp(s, "running") == 0) return PK_STATE_RUNNING;
    if (strcmp(s, "waiting") == 0) return PK_STATE_WAITING;
    if (strcmp(s, "error") == 0)   return PK_STATE_ERROR;
    if (strcmp(s, "frozen") == 0)  return PK_STATE_FROZEN;
    return PK_STATE_IDLE;
}

static bool parse_dots_array(json_cursor_t *c, uint8_t dots[PK_MAX_DOTS])
{
    if (!expect_char(c, '[')) {
        return false;
    }
    for (int i = 0; i < PK_MAX_DOTS; i++) {
        dots[i] = 0;
    }
    skip_ws(c);
    if (c->p < c->end && *c->p == ']') {
        c->p++;
        return true;
    }
    int idx = 0;
    while (c->p < c->end) {
        int64_t val = 0;
        if (!parse_json_int64(c, &val)) {
            return false;
        }
        if (idx < PK_MAX_DOTS) {
            if (val < 0) val = 0;
            if (val > 4) val = 4;
            dots[idx] = (uint8_t)val;
        }
        idx++;
        skip_ws(c);
        if (c->p < c->end && *c->p == ',') {
            c->p++;
            continue;
        }
        if (c->p < c->end && *c->p == ']') {
            c->p++;
            return true;
        }
        return false;
    }
    return false;
}

static bool parse_lane(json_cursor_t c, pk_pulse_lane_t *lane)
{
    if (!expect_char(&c, '{')) return false;
    unsigned fields = 0;
    do {
        char key[16];
        double number;
        if (!parse_json_string(&c, key, sizeof(key), JSON_STRING_RAW) || !expect_char(&c, ':')) return false;
        if (strcmp(key, "tag") == 0) {
            char tag[PK_MAX_LANE_TAG_LEN + 2];
            if (!parse_json_string(&c, tag, sizeof(tag), JSON_STRING_RAW)) return false;
            size_t len = strlen(tag);
            if (len == 0 || len > PK_MAX_LANE_TAG_LEN) return false;
            for (size_t i = 0; i < len; i++) {
                if ((unsigned char)tag[i] < 0x20 || (unsigned char)tag[i] > 0x7E) return false;
            }
            memcpy(lane->tag, tag, len + 1);
            fields |= 1U;
        } else if (strcmp(key, "color") == 0) {
            char color[9];
            if (!parse_json_string(&c, color, sizeof(color), JSON_STRING_RAW) ||
                !pk_parse_hex_color(color, &lane->color)) return false;
            fields |= 2U;
        } else if (strcmp(key, "bpm") == 0) {
            if (!parse_json_number_double(&c, &number)) return false;
            lane->bpm = (uint16_t)lround(fmin(fmax(number, 45), 180));
            fields |= 4U;
        } else if (strcmp(key, "amp") == 0) {
            if (!parse_json_number_double(&c, &number)) return false;
            lane->amp = (float)fmin(fmax(number, 0.1), 1.0);
            fields |= 8U;
        } else if (strcmp(key, "state") == 0) {
            char state[16];
            if (!parse_json_string(&c, state, sizeof(state), JSON_STRING_RAW)) return false;
            lane->state = parse_agent_state(state);
            if (lane->state == PK_STATE_IDLE && strcmp(state, "idle") != 0) return false;
            fields |= 16U;
        } else if (!skip_json_value(&c, 0)) {
            return false;
        }
    } while (expect_char(&c, ','));
    return fields == 31U && expect_char(&c, '}');
}

static void parse_lanes(json_cursor_t c, pk_pulse_msg_t *pulse)
{
    if (!c.p || !expect_char(&c, '[')) return;
    do {
        skip_ws(&c);
        const char *start = c.p;
        if (!skip_json_value(&c, 0)) return;
        pk_pulse_lane_t lane = {0};
        if (parse_lane((json_cursor_t){start, c.p}, &lane)) {
            pulse->lanes[pulse->lane_count++] = lane;
        }
    } while (pulse->lane_count < PK_MAX_LANES && expect_char(&c, ','));
}

static uint8_t parse_phase_offsets(json_cursor_t c, uint16_t offsets[PK_MAX_LANES])
{
    if (!c.p || !expect_char(&c, '[')) return 0;
    uint8_t count = 0;
    do {
        double value;
        if (count == PK_MAX_LANES || !parse_json_number_double(&c, &value) ||
            value < 0 || value >= 60000 || value != floor(value)) return 0;
        offsets[count++] = (uint16_t)value;
    } while (expect_char(&c, ','));
    return expect_char(&c, ']') ? count : 0;
}

bool pk_protocol_parse_line(const char *line, size_t len, pk_host_msg_t *out)
{
    if (!line || !out || len == 0 || len > PK_MAX_LINE_BYTES ||
        (len == PK_MAX_LINE_BYTES && line[len - 1] != '\n')) {
        return false;
    }

    memset(out, 0, sizeof(*out));
    out->version = PK_PROTOCOL_VERSION;
    out->type = PK_MSG_UNKNOWN;

    // Temporary staging fields so keys can appear in any order in the JSON object
    char type_str[24] = {0};
    bool has_type = false;
    int64_t version_val = PK_PROTOCOL_VERSION;

    char agent[PK_MAX_AGENT_LEN + 1] = {0};
    bool has_agent = false;
    char state_str[16] = {0};
    bool has_state = false;
    int64_t bpm_val = 62;
    bool has_bpm = false;
    double amp_val = 0.7;
    bool has_amp = false;
    char color_str[16] = {0};
    bool has_color = false;
    uint8_t dots[PK_MAX_DOTS] = {0};
    bool has_dots = false;
    char msg[PK_MAX_MSG_LEN + 1] = {0};
    bool has_msg = false;
    json_cursor_t lanes = {0};
    json_cursor_t phase = {0};
    uint32_t ecg_ms = 0;
    bool has_ecg_ms = false;

    char id[PK_MAX_GATE_ID_LEN + 1] = {0};
    bool has_id = false;
    char rule[PK_MAX_RULE_LEN + 1] = {0};
    char cmd[PK_MAX_CMD_LEN + 1] = {0};
    int64_t timeout_ms = 30000;
    char reason[PK_MAX_REASON_LEN + 1] = {0};

    int64_t brightness = 80;
    bool has_brightness = false;
    bool rgb = true;
    bool has_rgb = false;
    int64_t hold_ms = 1000;
    bool has_hold_ms = false;
    json_cursor_t welcome = {0};

    int64_t ts = 0;
    bool has_ts = false;

    json_cursor_t c = { .p = line, .end = line + len };
    if (!expect_char(&c, '{')) {
        return false;
    }
    skip_ws(&c);
    if (c.p < c.end && *c.p == '}') {
        return false; // empty object has no "t"
    }

    bool closed = false;
    while (c.p < c.end) {
        char key[32] = {0};
        if (!parse_json_string(&c, key, sizeof(key), JSON_STRING_RAW)) {
            return false;
        }
        if (!expect_char(&c, ':')) {
            return false;
        }

        if (strcmp(key, "t") == 0) {
            if (!parse_json_string(&c, type_str, sizeof(type_str), JSON_STRING_DISPLAY)) return false;
            has_type = true;
        } else if (strcmp(key, "v") == 0) {
            if (!parse_json_int64(&c, &version_val)) return false;
        } else if (strcmp(key, "agent") == 0) {
            if (!parse_json_string(&c, agent, sizeof(agent), JSON_STRING_DISPLAY)) return false;
            has_agent = true;
        } else if (strcmp(key, "state") == 0) {
            if (!parse_json_string(&c, state_str, sizeof(state_str), JSON_STRING_DISPLAY)) return false;
            has_state = true;
        } else if (strcmp(key, "bpm") == 0) {
            if (!parse_json_int64(&c, &bpm_val)) return false;
            has_bpm = true;
        } else if (strcmp(key, "amp") == 0) {
            if (!parse_json_number_double(&c, &amp_val)) return false;
            has_amp = true;
        } else if (strcmp(key, "color") == 0) {
            if (!parse_json_string(&c, color_str, sizeof(color_str), JSON_STRING_DISPLAY)) return false;
            has_color = true;
        } else if (strcmp(key, "dots") == 0) {
            if (!parse_dots_array(&c, dots)) return false;
            has_dots = true;
        } else if (strcmp(key, "msg") == 0) {
            if (!parse_json_string(&c, msg, sizeof(msg), JSON_STRING_DISPLAY)) return false;
            has_msg = true;
        } else if (strcmp(key, "lanes") == 0) {
            lanes.p = c.p;
            if (!skip_json_value(&c, 0)) return false;
            lanes.end = c.p;
        } else if (strcmp(key, "phase") == 0) {
            phase.p = c.p;
            if (!skip_json_value(&c, 0)) return false;
            phase.end = c.p;
        } else if (strcmp(key, "ecg_ms") == 0) {
            skip_ws(&c);
            json_cursor_t clock = c;
            double value;
            if (!skip_json_value(&c, 0)) return false;
            has_ecg_ms = parse_json_number_double(&clock, &value) && value >= 0 &&
                value < PK_ECG_CLOCK_PERIOD_MS && value == floor(value);
            if (has_ecg_ms) ecg_ms = (uint32_t)value;
        } else if (strcmp(key, "id") == 0) {
            if (!parse_json_string(&c, id, sizeof(id), JSON_STRING_DISPLAY)) return false;
            has_id = true;
        } else if (strcmp(key, "rule") == 0) {
            if (!parse_json_string(&c, rule, sizeof(rule), JSON_STRING_DISPLAY)) return false;
        } else if (strcmp(key, "cmd") == 0) {
            if (!parse_json_string(&c, cmd, sizeof(cmd), JSON_STRING_DISPLAY)) return false;
        } else if (strcmp(key, "timeout_ms") == 0) {
            if (!parse_json_int64(&c, &timeout_ms)) return false;
        } else if (strcmp(key, "reason") == 0) {
            if (!parse_json_string(&c, reason, sizeof(reason), JSON_STRING_DISPLAY)) return false;
        } else if (strcmp(key, "brightness") == 0) {
            if (!parse_json_int64(&c, &brightness)) return false;
            has_brightness = true;
        } else if (strcmp(key, "rgb") == 0) {
            if (!parse_json_bool(&c, &rgb)) return false;
            has_rgb = true;
        } else if (strcmp(key, "hold_ms") == 0) {
            if (!parse_json_int64(&c, &hold_ms)) return false;
            has_hold_ms = true;
        } else if (strcmp(key, "welcome") == 0) {
            welcome.p = c.p;
            if (!skip_json_value(&c, 0)) return false;
            welcome.end = c.p;
        } else if (strcmp(key, "ts") == 0) {
            if (!parse_json_int64(&c, &ts)) return false;
            has_ts = true;
        } else {
            // Forward-compatibility: ignore unknown fields cleanly
            if (!skip_json_value(&c, 0)) {
                return false;
            }
        }

        skip_ws(&c);
        if (c.p < c.end && *c.p == ',') {
            c.p++;
            continue;
        }
        if (c.p < c.end && *c.p == '}') {
            c.p++;
            closed = true;
            break;
        }
        return false;
    }

    skip_ws(&c);
    if (c.p != c.end || !has_type || !closed) {
        return false;
    }
    if (version_val != PK_PROTOCOL_VERSION) {
        out->version = (int)version_val;
        out->type = PK_MSG_UNKNOWN;
        return true;
    }

    if (strcmp(type_str, "pulse") == 0) {
        out->type = PK_MSG_PULSE;
        pk_pulse_msg_t *p = &out->data.pulse;
        parse_lanes(lanes, p);
        p->phase_count = parse_phase_offsets(phase, p->phase);
        p->has_ecg_ms = has_ecg_ms;
        p->ecg_ms = ecg_ms;
        if (has_agent) {
            memcpy(p->agent, agent, sizeof(p->agent));
            p->has_agent = true;
        }
        if (has_state) {
            p->state = parse_agent_state(state_str);
            p->has_state = true;
        }
        if (has_bpm) {
            if (bpm_val < 45) bpm_val = 45;
            if (bpm_val > 180) bpm_val = 180;
            p->bpm = (uint16_t)bpm_val;
            p->has_bpm = true;
        }
        if (has_amp) {
            if (amp_val < 0.1) amp_val = 0.1;
            if (amp_val > 1.0) amp_val = 1.0;
            p->amp = (float)amp_val;
            p->has_amp = true;
        }
        if (has_color && pk_parse_hex_color(color_str, &p->color)) {
            p->has_color = true;
        }
        if (has_dots) {
            memcpy(p->dots, dots, sizeof(p->dots));
            p->has_dots = true;
        }
        if (has_msg) {
            memcpy(p->msg, msg, sizeof(p->msg));
            p->has_msg = true;
        }
        return true;
    }

    if (strcmp(type_str, "gate") == 0) {
        if (!has_id || id[0] == '\0') {
            return false;
        }
        out->type = PK_MSG_GATE;
        pk_gate_msg_t *g = &out->data.gate;
        memcpy(g->id, id, sizeof(g->id));
        strcpy(g->agent, agent[0] ? agent : "Agent");
        strcpy(g->rule, rule[0] ? rule : "confirm");
        memcpy(g->cmd, cmd, sizeof(g->cmd));
        if (timeout_ms < 1000) timeout_ms = 1000;
        if (timeout_ms > 300000) timeout_ms = 300000;
        g->timeout_ms = (uint32_t)timeout_ms;
        return true;
    }

    if (strcmp(type_str, "gate_cancel") == 0) {
        out->type = PK_MSG_GATE_CANCEL;
        memcpy(out->data.gate_cancel.id, id, sizeof(out->data.gate_cancel.id));
        memcpy(out->data.gate_cancel.reason, reason, sizeof(out->data.gate_cancel.reason));
        return true;
    }

    if (strcmp(type_str, "cfg") == 0) {
        out->type = PK_MSG_CFG;
        pk_cfg_msg_t *cfg = &out->data.cfg;
        if (has_brightness) {
            if (brightness < 10) brightness = 10;
            if (brightness > 100) brightness = 100;
            cfg->brightness = (uint8_t)brightness;
            cfg->has_brightness = true;
        }
        if (has_rgb) {
            cfg->rgb = rgb;
            cfg->has_rgb = true;
        }
        if (has_hold_ms) {
            if (hold_ms < 500) hold_ms = 500;
            if (hold_ms > 2500) hold_ms = 2500;
            cfg->hold_ms = (uint16_t)hold_ms;
            cfg->has_hold_ms = true;
        }
        cfg->has_welcome = welcome.p &&
            parse_json_string(&welcome, cfg->welcome, sizeof(cfg->welcome), JSON_STRING_PRINTABLE);
        return true;
    }

    if (strcmp(type_str, "ping") == 0) {
        out->type = PK_MSG_PING;
        out->data.ping.ts = ts;
        out->data.ping.has_ts = has_ts;
        return true;
    }

    out->type = PK_MSG_UNKNOWN;
    return true;
}

static size_t append_json_escaped(char *buf, size_t cap, size_t pos, const char *s)
{
    if (!s) return pos;
    for (const char *p = s; *p; p++) {
        unsigned char ch = (unsigned char)*p;
        if (ch == '"' || ch == '\\') {
            if (pos + 2 >= cap) return 0;
            buf[pos++] = '\\';
            buf[pos++] = (char)ch;
        } else if (ch >= 0x20 && ch <= 0x7E) {
            if (pos + 1 >= cap) return 0;
            buf[pos++] = (char)ch;
        } else {
            if (pos + 1 >= cap) return 0;
            buf[pos++] = ' ';
        }
    }
    return pos;
}

size_t pk_format_hello(char *buf, size_t cap, const char *fw, const char *board, const char *mac)
{
    if (!buf || cap < 64) return 0;
    int n = snprintf(buf, cap, "{\"t\":\"hello\",\"v\":1,\"fw\":\"");
    if (n < 0 || (size_t)n >= cap) return 0;
    size_t pos = append_json_escaped(buf, cap, (size_t)n, fw ? fw : "0.1.0");
    if (pos == 0) return 0;
    int n2 = snprintf(buf + pos, cap - pos, "\",\"board\":\"");
    if (n2 < 0 || pos + (size_t)n2 >= cap) return 0;
    pos += (size_t)n2;
    pos = append_json_escaped(buf, cap, pos, board ? board : "waveshare-s3-1.47");
    if (pos == 0) return 0;
    int n3 = snprintf(buf + pos, cap - pos, "\",\"mac\":\"");
    if (n3 < 0 || pos + (size_t)n3 >= cap) return 0;
    pos += (size_t)n3;
    pos = append_json_escaped(buf, cap, pos, mac ? mac : "00:00:00:00:00:00");
    if (pos == 0) return 0;
    int n4 = snprintf(buf + pos, cap - pos, "\"}\n");
    if (n4 < 0 || pos + (size_t)n4 >= cap) return 0;
    return pos + (size_t)n4;
}

size_t pk_format_btn_focus(char *buf, size_t cap)
{
    if (!buf || cap < 32) return 0;
    int n = snprintf(buf, cap, "{\"t\":\"btn\",\"v\":1,\"action\":\"focus\"}\n");
    if (n < 0 || (size_t)n >= cap) return 0;
    return (size_t)n;
}

size_t pk_format_gate_resp(char *buf, size_t cap, const char *id, pk_gate_decision_t decision, uint32_t hold_ms)
{
    if (!buf || cap < 64) return 0;
    const char *dec_str = "deny";
    if (decision == PK_GATE_APPROVE) dec_str = "approve";
    else if (decision == PK_GATE_TIMEOUT) dec_str = "timeout";

    int n = snprintf(buf, cap, "{\"t\":\"gate_resp\",\"v\":1,\"id\":\"");
    if (n < 0 || (size_t)n >= cap) return 0;
    size_t pos = append_json_escaped(buf, cap, (size_t)n, id ? id : "");
    if (pos == 0) return 0;
    int n2 = snprintf(buf + pos, cap - pos, "\",\"decision\":\"%s\",\"hold_ms\":%lu}\n",
                      dec_str, (unsigned long)hold_ms);
    if (n2 < 0 || pos + (size_t)n2 >= cap) return 0;
    return pos + (size_t)n2;
}

size_t pk_format_pong(char *buf, size_t cap, int64_t ts, uint16_t fps)
{
    if (!buf || cap < 48) return 0;
    int n = snprintf(buf, cap, "{\"t\":\"pong\",\"v\":1,\"ts\":%lld,\"fps\":%u}\n",
                     (long long)ts, (unsigned)fps);
    if (n < 0 || (size_t)n >= cap) return 0;
    return (size_t)n;
}
