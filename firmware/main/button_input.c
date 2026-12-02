#include "button_input.h"
#include "board_config.h"

#include <string.h>

#ifdef ESP_PLATFORM
#include "driver/gpio.h"
#endif

void button_sm_init(button_sm_t *sm)
{
    if (!sm) return;
    memset(sm, 0, sizeof(*sm));
}

bool button_sm_step(button_sm_t *sm,
                    bool raw_pressed,
                    uint32_t now_ms,
                    uint32_t debounce_ms,
                    bool gate_active,
                    uint16_t hold_ms_threshold,
                    button_event_t *out_evt,
                    float *out_hold_progress)
{
    if (out_evt) {
        out_evt->type = BTN_EVT_NONE;
        out_evt->hold_ms = 0;
    }
    if (out_hold_progress) {
        *out_hold_progress = 0.0f;
    }
    if (!sm) return false;

    if (hold_ms_threshold < 100) hold_ms_threshold = 100;

    // Detect Gate transition: if button was ALREADY held before Gate arrived,
    // ignore that stale press until the user releases and presses fresh.
    if (gate_active && !sm->prev_gate_active) {
        sm->gate_decided = false;
        if (sm->stable_pressed) {
            sm->ignore_until_release = true;
        }
    } else if (!gate_active && sm->prev_gate_active) {
        sm->gate_decided = false;
        if (sm->stable_pressed) {
            // Do not fire focus when releasing a button that was held during Gate
            sm->ignore_until_release = true;
        }
    }
    sm->prev_gate_active = gate_active;

    // Debounce raw input
    if (raw_pressed != sm->raw_pressed) {
        sm->raw_pressed = raw_pressed;
        sm->last_raw_change_ms = now_ms;
    }

    bool prev_stable = sm->stable_pressed;
    if ((now_ms - sm->last_raw_change_ms) >= debounce_ms) {
        sm->stable_pressed = sm->raw_pressed;
    }

    // Rising edge (press)
    if (sm->stable_pressed && !prev_stable) {
        sm->press_start_ms = now_ms;
        sm->gate_decided = false;
    }

    // While held
    if (sm->stable_pressed) {
        if (sm->ignore_until_release) {
            return false;
        }
        uint32_t held = now_ms - sm->press_start_ms;
        if (gate_active && !sm->gate_decided) {
            float prog = (float)held / (float)hold_ms_threshold;
            if (prog > 1.0f) prog = 1.0f;
            if (out_hold_progress) {
                *out_hold_progress = prog;
            }
            if (held >= hold_ms_threshold) {
                sm->gate_decided = true;
                sm->ignore_until_release = true;
                if (out_evt) {
                    out_evt->type = BTN_EVT_GATE_APPROVE;
                    out_evt->hold_ms = held;
                }
                return true;
            }
        }
        return false;
    }

    // Falling edge (release)
    if (!sm->stable_pressed && prev_stable) {
        if (sm->ignore_until_release) {
            sm->ignore_until_release = false;
            return false;
        }
        uint32_t held = now_ms - sm->press_start_ms;
        if (gate_active) {
            if (!sm->gate_decided) {
                sm->gate_decided = true;
                if (out_evt) {
                    out_evt->type = BTN_EVT_GATE_DENY;
                    out_evt->hold_ms = held;
                }
                return true;
            }
        } else {
            if (out_evt) {
                out_evt->type = BTN_EVT_SHORT_FOCUS;
                out_evt->hold_ms = held;
            }
            return true;
        }
    }

    return false;
}

#ifdef ESP_PLATFORM
static button_sm_t s_btn_sm;

void button_input_init(void)
{
    gpio_config_t io_conf = {
        .pin_bit_mask = 1ULL << PIN_BOOT_BTN,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    gpio_config(&io_conf);
    button_sm_init(&s_btn_sm);
}

bool button_input_poll(uint32_t now_ms,
                       bool gate_active,
                       uint16_t hold_ms_threshold,
                       button_event_t *out_evt,
                       float *out_hold_progress)
{
    bool raw_pressed = (gpio_get_level(PIN_BOOT_BTN) == 0);
    return button_sm_step(&s_btn_sm, raw_pressed, now_ms, BTN_DEBOUNCE_MS,
                          gate_active, hold_ms_threshold, out_evt, out_hold_progress);
}
#endif
