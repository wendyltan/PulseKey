#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PK_PROTOCOL_VERSION     1
#define PK_MAX_LINE_BYTES       512
#define PK_MAX_AGENT_LEN        16
#define PK_MAX_MSG_LEN          28
#define PK_MAX_DOTS             6
#define PK_MAX_LANES            3
#define PK_MAX_LANE_TAG_LEN     8
#define PK_ECG_CLOCK_PERIOD_MS  960000U
#define PK_MAX_GATE_ID_LEN      32
#define PK_MAX_RULE_LEN         32
#define PK_MAX_CMD_LEN          128
#define PK_MAX_REASON_LEN       32
#define PK_MAX_WELCOME_LEN      48

typedef enum {
    PK_STATE_IDLE = 0,
    PK_STATE_RUNNING = 1,
    PK_STATE_WAITING = 2,
    PK_STATE_ERROR = 3,
    PK_STATE_FROZEN = 4,
} pk_agent_state_t;

typedef enum {
    PK_DOT_OFF = 0,
    PK_DOT_IDLE = 1,
    PK_DOT_RUNNING = 2,
    PK_DOT_WAITING = 3,
    PK_DOT_ERROR = 4,
} pk_dot_state_t;

typedef enum {
    PK_MSG_INVALID = 0,
    PK_MSG_UNKNOWN = 1,
    PK_MSG_PULSE = 2,
    PK_MSG_GATE = 3,
    PK_MSG_GATE_CANCEL = 4,
    PK_MSG_CFG = 5,
    PK_MSG_PING = 6,
} pk_msg_type_t;

typedef enum {
    PK_GATE_APPROVE = 0,
    PK_GATE_DENY = 1,
    PK_GATE_TIMEOUT = 2,
} pk_gate_decision_t;

typedef struct {
    uint8_t r;
    uint8_t g;
    uint8_t b;
} pk_rgb8_t;

typedef struct {
    char tag[PK_MAX_LANE_TAG_LEN + 1];
    pk_rgb8_t color;
    uint16_t bpm;
    float amp;
    pk_agent_state_t state;
} pk_pulse_lane_t;

typedef struct {
    char agent[PK_MAX_AGENT_LEN + 1];
    pk_agent_state_t state;
    uint16_t bpm;
    float amp;
    pk_rgb8_t color;
    uint8_t dots[PK_MAX_DOTS];
    char msg[PK_MAX_MSG_LEN + 1];
    pk_pulse_lane_t lanes[PK_MAX_LANES];
    uint8_t lane_count;
    uint16_t phase[PK_MAX_LANES];
    uint8_t phase_count;
    uint32_t ecg_ms;
    bool has_ecg_ms;
    bool has_agent;
    bool has_state;
    bool has_bpm;
    bool has_amp;
    bool has_color;
    bool has_dots;
    bool has_msg;
} pk_pulse_msg_t;

typedef struct {
    char id[PK_MAX_GATE_ID_LEN + 1];
    char agent[PK_MAX_AGENT_LEN + 1];
    char rule[PK_MAX_RULE_LEN + 1];
    char cmd[PK_MAX_CMD_LEN + 1];
    uint32_t timeout_ms;
} pk_gate_msg_t;

typedef struct {
    char id[PK_MAX_GATE_ID_LEN + 1];
    char reason[PK_MAX_REASON_LEN + 1];
} pk_gate_cancel_msg_t;

typedef struct {
    uint8_t brightness;
    bool rgb;
    uint16_t hold_ms;
    bool has_brightness;
    bool has_rgb;
    bool has_hold_ms;
    char welcome[PK_MAX_WELCOME_LEN + 1];
    bool has_welcome;
} pk_cfg_msg_t;

typedef struct {
    int64_t ts;
    bool has_ts;
} pk_ping_msg_t;

typedef struct {
    pk_msg_type_t type;
    int version;
    union {
        pk_pulse_msg_t pulse;
        pk_gate_msg_t gate;
        pk_gate_cancel_msg_t gate_cancel;
        pk_cfg_msg_t cfg;
        pk_ping_msg_t ping;
    } data;
} pk_host_msg_t;

/**
 * @brief Parse a single UTF-8 JSON line (Host -> Device) per docs/protocol.md v1.
 * Unknown fields are ignored safely; numeric ranges are clamped to spec bounds.
 */
bool pk_protocol_parse_line(const char *line, size_t len, pk_host_msg_t *out);

/**
 * @brief Parse "#RRGGBB" hex string into pk_rgb8_t.
 */
bool pk_parse_hex_color(const char *hex, pk_rgb8_t *out);

/**
 * @brief Format Device -> Host NDJSON lines (always '\n'-terminated).
 * Returns byte length written (excluding NUL), or 0 on buffer overflow.
 */
size_t pk_format_hello(char *buf, size_t cap, const char *fw, const char *board, const char *mac);
size_t pk_format_btn_focus(char *buf, size_t cap);
size_t pk_format_gate_resp(char *buf, size_t cap, const char *id, pk_gate_decision_t decision, uint32_t hold_ms);
size_t pk_format_pong(char *buf, size_t cap, int64_t ts, uint16_t fps);

#ifdef __cplusplus
}
#endif
