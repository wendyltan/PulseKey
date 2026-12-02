#include <stdio.h>
#include <string.h>

#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_timer.h"
#include "nvs.h"
#include "nvs_flash.h"

#include "board_config.h"
#include "button_input.h"
#include "cdc_transport.h"
#include "display_driver.h"
#include "protocol.h"
#include "rgb_led.h"
#include "session_sm.h"
#include "ui_renderer.h"

static const char *TAG = "pulsekey";

typedef struct {
    SemaphoreHandle_t lock;
    ui_view_state_t view;
    pk_session_sm_t session;

    uint8_t brightness;
    bool rgb_enabled;
    uint16_t hold_ms;

    uint32_t gate_start_ms;
    uint32_t gate_timeout_ms;
    uint32_t gate_generation;

    uint16_t measured_fps;
} app_state_t;

static app_state_t s_app;
static char s_mac_str[20] = "00:00:00:00:00:00";
static char s_welcome[PK_MAX_WELCOME_LEN + 1] = "Hello Wendy, Welcome back";
static QueueHandle_t s_welcome_updates;

static void load_welcome(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_LOGW(TAG, "Recovering NVS (%s)", esp_err_to_name(err));
        err = nvs_flash_erase();
        if (err == ESP_OK) err = nvs_flash_init();
    }
    if (err != ESP_OK) {
        ESP_LOGW(TAG, "NVS init failed: %s", esp_err_to_name(err));
        return;
    }

    nvs_handle_t handle;
    err = nvs_open("pulsekey", NVS_READONLY, &handle);
    if (err == ESP_OK) {
        char stored[sizeof(s_welcome)];
        size_t size = sizeof(stored);
        err = nvs_get_str(handle, "welcome", stored, &size);
        nvs_close(handle);
        if (err == ESP_OK) memcpy(s_welcome, stored, size);
    }
    if (err != ESP_OK && err != ESP_ERR_NVS_NOT_FOUND) {
        ESP_LOGW(TAG, "Welcome read failed: %s", esp_err_to_name(err));
    }
}

static void save_welcome(const char *welcome)
{
    if (strcmp(s_welcome, welcome) == 0) return;

    nvs_handle_t handle;
    esp_err_t err = nvs_open("pulsekey", NVS_READWRITE, &handle);
    if (err == ESP_OK) {
        err = nvs_set_str(handle, "welcome", welcome);
        if (err == ESP_OK) err = nvs_commit(handle);
        nvs_close(handle);
    }
    if (err == ESP_OK) {
        strcpy(s_welcome, welcome);
    } else {
        ESP_LOGW(TAG, "Welcome write failed: %s", esp_err_to_name(err));
    }
}

static uint32_t uptime_ms(void)
{
    return (uint32_t)(esp_timer_get_time() / 1000ULL);
}

static void apply_standby_defaults(ui_view_state_t *v)
{
    snprintf(v->agent, sizeof(v->agent), "PULSEKEY");
    v->state = PK_STATE_IDLE;
    v->bpm = STANDBY_BPM;
    v->amp = 0.65f;
    v->color = (pk_rgb8_t){0x38, 0xBD, 0xF8}; // Ice blue
    memset(v->dots, 0, sizeof(v->dots));
    snprintf(v->msg, sizeof(v->msg), "STANDBY");
    v->online = false;
    v->lane_count = 0;
    v->phase_count = 0;
    v->has_ecg_ms = false;
}

static void send_hello(void)
{
    char buf[160];
    size_t n = pk_format_hello(buf, sizeof(buf), PULSEKEY_FW_VERSION, PULSEKEY_BOARD_ID, s_mac_str);
    if (n > 0) {
        cdc_transport_send(buf, n);
    }
}

static void send_gate_resp(const char *id, pk_gate_decision_t decision, uint32_t hold_ms)
{
    char buf[160];
    size_t n = pk_format_gate_resp(buf, sizeof(buf), id, decision, hold_ms);
    if (n > 0) {
        cdc_transport_send(buf, n);
    }
}

static void handle_host_line(const char *line, size_t len, void *ctx)
{
    (void)ctx;
    pk_host_msg_t msg;
    if (!pk_protocol_parse_line(line, len, &msg)) {
        return;
    }

    uint32_t now = uptime_ms();
    bool send_hello_now = false;
    bool send_pong_now = false;
    int64_t pong_ts = 0;
    uint16_t fps_snapshot = TARGET_FPS;
    bool apply_brightness = false;
    uint8_t new_brightness = 80;

    xSemaphoreTake(s_app.lock, portMAX_DELAY);
    send_hello_now = pk_session_sm_on_host_msg(&s_app.session,
                                               msg.type == PK_MSG_PING,
                                               msg.type == PK_MSG_PULSE,
                                               now);

    switch (msg.type) {
    case PK_MSG_PULSE: {
        const pk_pulse_msg_t *p = &msg.data.pulse;
        if (p->has_agent) memcpy(s_app.view.agent, p->agent, sizeof(s_app.view.agent));
        if (p->has_state) s_app.view.state = p->state;
        if (p->has_bpm) s_app.view.bpm = p->bpm;
        if (p->has_amp) s_app.view.amp = p->amp;
        if (p->has_color) s_app.view.color = p->color;
        if (p->has_dots) memcpy(s_app.view.dots, p->dots, sizeof(s_app.view.dots));
        if (p->has_msg) memcpy(s_app.view.msg, p->msg, sizeof(s_app.view.msg));
        s_app.view.lane_count = p->lane_count;
        memcpy(s_app.view.lanes, p->lanes, sizeof(p->lanes));
        s_app.view.phase_count = p->phase_count;
        memcpy(s_app.view.phase, p->phase, sizeof(p->phase));
        s_app.view.has_ecg_ms = p->has_ecg_ms;
        s_app.view.ecg_ms = p->ecg_ms;
        s_app.view.ecg_received_ms = now;
        s_app.view.online = true;
        break;
    }
    case PK_MSG_GATE: {
        const pk_gate_msg_t *g = &msg.data.gate;
        // A gate can be canceled before the renderer sees it.
        s_app.view.boot_welcome[0] = '\0';
        s_app.view.gate_active = true;
        memcpy(s_app.view.gate_id, g->id, sizeof(s_app.view.gate_id));
        memcpy(s_app.view.gate_agent, g->agent, sizeof(s_app.view.gate_agent));
        memcpy(s_app.view.gate_rule, g->rule, sizeof(s_app.view.gate_rule));
        memcpy(s_app.view.gate_cmd, g->cmd, sizeof(s_app.view.gate_cmd));
        s_app.view.gate_hold_progress = 0.0f;
        s_app.gate_start_ms = now;
        s_app.gate_timeout_ms = g->timeout_ms;
        s_app.view.gate_remaining_ms = g->timeout_ms;
        s_app.gate_generation++;
        break;
    }
    case PK_MSG_GATE_CANCEL: {
        const pk_gate_cancel_msg_t *gc = &msg.data.gate_cancel;
        if (s_app.view.gate_active &&
            (gc->id[0] == '\0' || strcmp(gc->id, s_app.view.gate_id) == 0)) {
            s_app.view.gate_active = false;
            s_app.view.gate_hold_progress = 0.0f;
        }
        break;
    }
    case PK_MSG_CFG: {
        const pk_cfg_msg_t *c = &msg.data.cfg;
        if (c->has_brightness) {
            s_app.brightness = c->brightness;
            apply_brightness = true;
            new_brightness = c->brightness;
        }
        if (c->has_rgb) {
            s_app.rgb_enabled = c->rgb;
        }
        if (c->has_hold_ms) {
            s_app.hold_ms = c->hold_ms;
        }
        break;
    }
    case PK_MSG_PING:
        send_pong_now = true;
        pong_ts = msg.data.ping.ts;
        fps_snapshot = s_app.measured_fps;
        break;
    default:
        break;
    }

    xSemaphoreGive(s_app.lock);

    if (apply_brightness) {
        display_set_brightness(new_brightness);
    }
    if (msg.type == PK_MSG_CFG && msg.data.cfg.has_welcome) {
        xQueueOverwrite(s_welcome_updates, msg.data.cfg.welcome);
    }
    if (send_hello_now) {
        send_hello();
    }
    if (send_pong_now) {
        char buf[96];
        size_t n = pk_format_pong(buf, sizeof(buf), pong_ts, fps_snapshot);
        if (n > 0) {
            cdc_transport_send(buf, n);
        }
    }
}

static void comms_task(void *arg)
{
    (void)arg;

    while (1) {
        bool conn = cdc_transport_is_connected();
        uint32_t now = uptime_ms();

        xSemaphoreTake(s_app.lock, portMAX_DELAY);
        bool need_hello = pk_session_sm_should_send_hello(&s_app.session, conn, now, HELLO_RETRY_INTERVAL_MS);
        xSemaphoreGive(s_app.lock);

        if (need_hello) {
            send_hello();
        }

        cdc_transport_poll_lines(handle_host_line, NULL, 10);
    }
}

static void render_task(void *arg)
{
    (void)arg;
    // All lanes share one scope-sized trail in internal SRAM.
    ui_renderer_t *ui = (ui_renderer_t *)heap_caps_calloc(1, sizeof(ui_renderer_t), MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    if (!ui) {
        ESP_LOGE(TAG, "Failed to allocate ui_renderer_t");
        vTaskDelete(NULL);
        return;
    }
    ui_renderer_init(ui);

    uint64_t prev_us = (uint64_t)esp_timer_get_time();
    uint32_t fps_window_start_ms = uptime_ms();
    uint32_t frames_in_window = 0;
    uint32_t last_gate_gen = 0;

    TickType_t last_wake = xTaskGetTickCount();
    unsigned tick_remainder = 0;

    while (1) {
        uint64_t now_us = (uint64_t)esp_timer_get_time();
        float dt_sec = (float)(now_us - prev_us) / 1000000.0f;
        prev_us = now_us;
        uint32_t now_ms = (uint32_t)(now_us / 1000ULL);

        ui_view_state_t view_copy;
        uint16_t hold_threshold = 1000;
        bool rgb_en = true;
        bool gate_timed_out = false;
        char timeout_gate_id[PK_MAX_GATE_ID_LEN + 1] = {0};
        uint32_t gate_gen = 0;

        xSemaphoreTake(s_app.lock, portMAX_DELAY);

        // Revert to resting standby if host telemetry stops and reset the handshake.
        if (pk_session_sm_check_timeout(&s_app.session, now_ms, HOST_TELEMETRY_TIMEOUT_MS)) {
            apply_standby_defaults(&s_app.view);
        }

        // Check active Gate timeout
        if (s_app.view.gate_active) {
            uint32_t elapsed = now_ms - s_app.gate_start_ms;
            if (elapsed >= s_app.gate_timeout_ms) {
                s_app.view.gate_active = false;
                s_app.view.gate_remaining_ms = 0;
                s_app.view.gate_hold_progress = 0.0f;
                gate_timed_out = true;
                memcpy(timeout_gate_id, s_app.view.gate_id, sizeof(timeout_gate_id));
            } else {
                s_app.view.gate_remaining_ms = s_app.gate_timeout_ms - elapsed;
            }
        }

        hold_threshold = s_app.hold_ms;
        rgb_en = s_app.rgb_enabled;
        gate_gen = s_app.gate_generation;
        view_copy = s_app.view;
        xSemaphoreGive(s_app.lock);

        if (gate_timed_out) {
            send_gate_resp(timeout_gate_id, PK_GATE_TIMEOUT, 0);
        }

        // If a new Gate replaced an existing Gate while button was held, force release first
        if (gate_gen != last_gate_gen && view_copy.gate_active) {
            last_gate_gen = gate_gen;
            button_event_t dummy_evt;
            float dummy_prog = 0.0f;
            button_input_poll(now_ms, false, hold_threshold, &dummy_evt, &dummy_prog);
        }

        button_event_t btn_evt;
        float hold_prog = 0.0f;
        bool has_evt = button_input_poll(now_ms, view_copy.gate_active, hold_threshold, &btn_evt, &hold_prog);
        view_copy.gate_hold_progress = hold_prog;

        if (has_evt) {
            if (btn_evt.type == BTN_EVT_SHORT_FOCUS) {
                char buf[64];
                size_t n = pk_format_btn_focus(buf, sizeof(buf));
                if (n > 0) cdc_transport_send(buf, n);
            } else if (btn_evt.type == BTN_EVT_GATE_APPROVE || btn_evt.type == BTN_EVT_GATE_DENY) {
                pk_gate_decision_t dec = (btn_evt.type == BTN_EVT_GATE_APPROVE) ? PK_GATE_APPROVE : PK_GATE_DENY;
                char decided_id[PK_MAX_GATE_ID_LEN + 1] = {0};
                bool still_same_gate = false;
                xSemaphoreTake(s_app.lock, portMAX_DELAY);
                if (s_app.view.gate_active && strcmp(s_app.view.gate_id, view_copy.gate_id) == 0) {
                    s_app.view.gate_active = false;
                    s_app.view.gate_hold_progress = 0.0f;
                    memcpy(decided_id, s_app.view.gate_id, sizeof(decided_id));
                    still_same_gate = true;
                }
                xSemaphoreGive(s_app.lock);
                if (still_same_gate) {
                    send_gate_resp(decided_id, dec, btn_evt.hold_ms);
                    view_copy.gate_active = false;
                }
            }
        }

        uint16_t *fb = display_get_back_buffer();
        display_region_t dirty[UI_MAX_DIRTY_REGIONS];
        size_t dirty_count = ui_renderer_render(ui, fb, &view_copy, dt_sec, now_ms, dirty);
        display_present(dirty, dirty_count);

        rgb_led_update(rgb_en, view_copy.gate_active, view_copy.state,
                       ui->rgb_color, ui->rgb_flash, now_ms);

        if (now_ms - fps_window_start_ms >= 1000) {
            uint32_t window_ms = now_ms - fps_window_start_ms;
            uint16_t fps = (uint16_t)((frames_in_window * 1000U + window_ms / 2) / window_ms);
            frames_in_window = 0;
            fps_window_start_ms = now_ms;
            xSemaphoreTake(s_app.lock, portMAX_DELAY);
            s_app.measured_fps = fps;
            xSemaphoreGive(s_app.lock);
        }
        frames_in_window++;

        vTaskDelayUntil(&last_wake, frame_period_ticks(configTICK_RATE_HZ, &tick_remainder));
    }
}

void app_main(void)
{
    uint8_t mac[6] = {0};
    if (esp_read_mac(mac, ESP_MAC_WIFI_STA) == ESP_OK) {
        snprintf(s_mac_str, sizeof(s_mac_str), "%02X:%02X:%02X:%02X:%02X:%02X",
                 mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
    }

    memset(&s_app, 0, sizeof(s_app));
    s_app.lock = xSemaphoreCreateMutex();
    pk_session_sm_init(&s_app.session);
    s_app.brightness = 80;
    s_app.rgb_enabled = true;
    s_app.hold_ms = 1000;
    s_app.measured_fps = TARGET_FPS;
    apply_standby_defaults(&s_app.view);
    load_welcome();
    memcpy(s_app.view.boot_welcome, s_welcome, sizeof(s_welcome));
    StaticQueue_t welcome_queue;
    uint8_t welcome_queue_item[sizeof(s_welcome)];
    s_welcome_updates = xQueueCreateStatic(1, sizeof(s_welcome), welcome_queue_item, &welcome_queue);

    ESP_LOGI(TAG, "Initializing PulseKey firmware %s (%s)", PULSEKEY_FW_VERSION, s_mac_str);

    if (!display_driver_init()) {
        ESP_LOGE(TAG, "Display init failed");
    }
    rgb_led_init();
    button_input_init();
    cdc_transport_init();

    xTaskCreatePinnedToCore(comms_task, "pk_comms", 6144, NULL, 4, NULL, 0);
    xTaskCreatePinnedToCore(render_task, "pk_render", 8192, NULL, 5, NULL, 1);

    // Persist the latest request on the main task so serial RX can keep draining.
    char next_welcome[sizeof(s_welcome)];
    while (1) {
        if (xQueueReceive(s_welcome_updates, next_welcome, portMAX_DELAY) == pdTRUE) {
            save_welcome(next_welcome);
        }
    }
}
