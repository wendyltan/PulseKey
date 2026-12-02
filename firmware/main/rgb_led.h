#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

void rgb_led_init(void);

/**
 * @brief Update onboard WS2812 RGB LED based on ECG R-wave flash & system state.
 * @param enabled        Master enable from cfg.rgb
 * @param gate_active    High-frequency crimson alert override
 * @param state          Current agent state (idle/running/waiting/error/frozen)
 * @param primary_color  Primary RGB color from pulse/standby
 * @param r_flash        0.0..1.0 decaying R-wave peak flash intensity
 * @param now_ms         Current uptime in milliseconds
 */
void rgb_led_update(bool enabled,
                    bool gate_active,
                    pk_agent_state_t state,
                    pk_rgb8_t primary_color,
                    float r_flash,
                    uint32_t now_ms);

#ifdef __cplusplus
}
#endif
