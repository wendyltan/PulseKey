#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "display_driver.h"
#include "protocol.h"
#include "ecg_synth.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    // Telemetry state
    char agent[PK_MAX_AGENT_LEN + 1];
    pk_agent_state_t state;
    uint16_t bpm;
    float amp;
    pk_rgb8_t color;
    uint8_t dots[PK_MAX_DOTS];
    char msg[PK_MAX_MSG_LEN + 1];
    bool online;
    pk_pulse_lane_t lanes[PK_MAX_LANES];
    uint8_t lane_count;
    uint16_t phase[PK_MAX_LANES];
    uint8_t phase_count;
    bool has_ecg_ms;
    uint32_t ecg_ms;
    uint32_t ecg_received_ms;

    char boot_welcome[PK_MAX_WELCOME_LEN + 1];

    // Gate overlay state
    bool gate_active;
    char gate_id[PK_MAX_GATE_ID_LEN + 1];
    char gate_agent[PK_MAX_AGENT_LEN + 1];
    char gate_rule[PK_MAX_RULE_LEN + 1];
    char gate_cmd[PK_MAX_CMD_LEN + 1];
    uint32_t gate_remaining_ms;
    float gate_hold_progress;
} ui_view_state_t;

typedef struct {
    uint8_t phosphor[ECG_SCOPE_W * ECG_SCOPE_H];
    ecg_engine_t ecg[PK_MAX_LANES];
    char lane_tags[PK_MAX_LANES][PK_MAX_LANE_TAG_LEN + 1];
    uint8_t active_tracks;
    bool used_host_clock;
    pk_rgb8_t rgb_color;
    float rgb_flash;
    bool redraw_all;
    enum {
        UI_WELCOME_PENDING,
        UI_WELCOME_SHOWING,
        UI_WELCOME_DONE,
    } welcome_state;
    uint32_t welcome_started_ms;
    bool gate_shown;
    bool last_gate_pulse;
    uint32_t last_gate_seconds;
    float last_gate_progress;
    char last_gate_agent[PK_MAX_AGENT_LEN + 1];
    char last_gate_rule[PK_MAX_RULE_LEN + 1];
    char last_gate_cmd[PK_MAX_CMD_LEN + 1];
    char last_agent[PK_MAX_AGENT_LEN + 1];
    uint8_t last_dots[PK_MAX_DOTS];
    char last_msg[PK_MAX_MSG_LEN + 1];
    uint16_t last_bpm;
    uint16_t last_readout_color;
    pk_agent_state_t last_state;
    bool last_online;
} ui_renderer_t;

void ui_renderer_init(ui_renderer_t *ui);

#define UI_MAX_DIRTY_REGIONS 5

/**
 * @brief Render one frame into a 320x172 RGB565 framebuffer, returning its dirty rectangle count.
 */
size_t ui_renderer_render(ui_renderer_t *ui,
                          uint16_t *fb,
                          const ui_view_state_t *view,
                          float dt_sec,
                          uint32_t now_ms,
                          display_region_t dirty[UI_MAX_DIRTY_REGIONS]);

#ifdef __cplusplus
}
#endif
