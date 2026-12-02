#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    BTN_EVT_NONE = 0,
    BTN_EVT_SHORT_FOCUS = 1,
    BTN_EVT_GATE_APPROVE = 2,
    BTN_EVT_GATE_DENY = 3,
} button_event_type_t;

typedef struct {
    button_event_type_t type;
    uint32_t hold_ms;
} button_event_t;

typedef struct {
    bool raw_pressed;
    bool stable_pressed;
    uint32_t last_raw_change_ms;
    uint32_t press_start_ms;
    bool prev_gate_active;
    bool ignore_until_release;
    bool gate_decided;
} button_sm_t;

void button_sm_init(button_sm_t *sm);

/**
 * @brief Step pure button debounce + Gate anti-accidental-press state machine.
 * Returns true if an event was emitted in `out_evt`, and outputs live `out_hold_progress` (0..1).
 */
bool button_sm_step(button_sm_t *sm,
                    bool raw_pressed,
                    uint32_t now_ms,
                    uint32_t debounce_ms,
                    bool gate_active,
                    uint16_t hold_ms_threshold,
                    button_event_t *out_evt,
                    float *out_hold_progress);

void button_input_init(void);
bool button_input_poll(uint32_t now_ms,
                       bool gate_active,
                       uint16_t hold_ms_threshold,
                       button_event_t *out_evt,
                       float *out_hold_progress);

#ifdef __cplusplus
}
#endif
