#include "rgb_led.h"
#include "board_config.h"
#include "led_strip_encoder.h"

#include <math.h>
#include "driver/rmt_tx.h"
#include "esp_check.h"
#include "esp_log.h"

static const char *TAG = "rgb_led";

static rmt_channel_handle_t s_led_chan = NULL;
static rmt_encoder_handle_t s_led_encoder = NULL;
static uint8_t s_last_grb[3] = {0xFF, 0xFF, 0xFF};

static void send_grb(uint8_t g, uint8_t r, uint8_t b)
{
    if (!s_led_chan || !s_led_encoder) return;
    if (s_last_grb[0] == g && s_last_grb[1] == r && s_last_grb[2] == b) {
        return;
    }
    uint8_t grb[3] = {g, r, b};
    rmt_transmit_config_t tx_cfg = {
        .loop_count = 0,
    };
    if (rmt_transmit(s_led_chan, s_led_encoder, grb, sizeof(grb), &tx_cfg) == ESP_OK) {
        rmt_tx_wait_all_done(s_led_chan, 10);
        s_last_grb[0] = g;
        s_last_grb[1] = r;
        s_last_grb[2] = b;
    }
}

void rgb_led_init(void)
{
    rmt_tx_channel_config_t tx_chan_config = {
        .clk_src = RMT_CLK_SRC_DEFAULT,
        .gpio_num = PIN_RGB_LED,
        .mem_block_symbols = 64,
        .resolution_hz = RGB_RMT_RESOLUTION_HZ,
        .trans_queue_depth = 4,
    };
    if (rmt_new_tx_channel(&tx_chan_config, &s_led_chan) != ESP_OK) {
        ESP_LOGE(TAG, "rmt_new_tx_channel failed");
        return;
    }
    led_strip_encoder_config_t encoder_config = {
        .resolution = RGB_RMT_RESOLUTION_HZ,
    };
    if (rmt_new_led_strip_encoder(&encoder_config, &s_led_encoder) != ESP_OK) {
        ESP_LOGE(TAG, "rmt_new_led_strip_encoder failed");
        return;
    }
    if (rmt_enable(s_led_chan) != ESP_OK) {
        ESP_LOGE(TAG, "rmt_enable failed");
        return;
    }
    send_grb(0, 0, 0);
}

void rgb_led_update(bool enabled,
                    bool gate_active,
                    pk_agent_state_t state,
                    pk_rgb8_t primary_color,
                    float r_flash,
                    uint32_t now_ms)
{
    if (!enabled) {
        send_grb(0, 0, 0);
        return;
    }

    if (r_flash < 0.0f) r_flash = 0.0f;
    if (r_flash > 1.0f) r_flash = 1.0f;

    float r = 0.0f, g = 0.0f, b = 0.0f;

    if (gate_active) {
        // High-frequency crimson alert (~4.5 Hz)
        float phase = (float)(now_ms % 220) / 220.0f;
        float pulse = (phase < 0.45f) ? 1.0f : 0.12f;
        r = 210.0f * pulse;
        g = 10.0f * pulse;
        b = 18.0f * pulse;
    } else if (state == PK_STATE_WAITING) {
        // Warm amber breathing (~0.85 Hz)
        float breath = 0.5f + 0.5f * sinf((float)now_ms * 0.0053f);
        float level = 0.06f + 0.42f * (breath * breath) + 0.18f * r_flash;
        if (level > 0.70f) level = 0.70f;
        r = 245.0f * level;
        g = 158.0f * level;
        b = 11.0f * level;
    } else if (state == PK_STATE_ERROR) {
        // Urgent crimson-orange beat synchronized with R-wave
        float strobe = 0.5f + 0.5f * sinf((float)now_ms * 0.015f);
        float level = 0.10f + 0.55f * fmaxf(r_flash, strobe * 0.5f);
        r = 239.0f * level;
        g = 48.0f * level;
        b = 48.0f * level;
    } else if (state == PK_STATE_FROZEN) {
        // Dim steady cool slate
        r = (float)primary_color.r * 0.07f;
        g = (float)primary_color.g * 0.07f;
        b = (float)primary_color.b * 0.07f;
    } else {
        // Idle / Running: subtle ambient glow + crisp R-wave peak flash following primary color
        float level = 0.06f + 0.58f * r_flash;
        r = (float)primary_color.r * level;
        g = (float)primary_color.g * level;
        b = (float)primary_color.b * level;
    }

    uint8_t u8_r = (uint8_t)(r > 255.0f ? 255.0f : r);
    uint8_t u8_g = (uint8_t)(g > 255.0f ? 255.0f : g);
    uint8_t u8_b = (uint8_t)(b > 255.0f ? 255.0f : b);
    send_grb(u8_g, u8_r, u8_b);
}
