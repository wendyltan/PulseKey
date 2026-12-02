#include "cdc_transport.h"
#include "protocol.h"

#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "driver/usb_serial_jtag.h"
#include "esp_log.h"

static const char *TAG = "cdc";

static SemaphoreHandle_t s_tx_mutex = NULL;
static char s_rx_line[PK_MAX_LINE_BYTES + 2];
static size_t s_rx_pos = 0;
static bool s_rx_overflow = false;

void cdc_transport_init(void)
{
    s_tx_mutex = xSemaphoreCreateMutex();
    usb_serial_jtag_driver_config_t cfg = {
        .tx_buffer_size = 1024,
        .rx_buffer_size = 2048,
    };
    esp_err_t err = usb_serial_jtag_driver_install(&cfg);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "usb_serial_jtag_driver_install failed: %d", (int)err);
    }
}

bool cdc_transport_is_connected(void)
{
    return usb_serial_jtag_is_connected();
}

void cdc_transport_send(const char *data, size_t len)
{
    if (!data || len == 0) return;
    if (!usb_serial_jtag_is_driver_installed() || !usb_serial_jtag_is_connected()) {
        return;
    }
    if (s_tx_mutex && xSemaphoreTake(s_tx_mutex, pdMS_TO_TICKS(50)) == pdTRUE) {
        usb_serial_jtag_write_bytes(data, len, pdMS_TO_TICKS(20));
        xSemaphoreGive(s_tx_mutex);
    }
}

void cdc_transport_poll_lines(cdc_line_cb_t cb, void *ctx, uint32_t wait_ms)
{
    if (!usb_serial_jtag_is_driver_installed()) {
        vTaskDelay(pdMS_TO_TICKS(wait_ms));
        return;
    }

    uint8_t chunk[128];
    int reads = 0;
    while (reads < 8) {
        TickType_t ticks = (reads == 0) ? pdMS_TO_TICKS(wait_ms) : 0;
        int n = usb_serial_jtag_read_bytes(chunk, sizeof(chunk), ticks);
        if (n <= 0) {
            break;
        }
        for (int i = 0; i < n; i++) {
            char ch = (char)chunk[i];
            if (ch == '\n') {
                if (!s_rx_overflow && s_rx_pos > 0) {
                    while (s_rx_pos > 0 && s_rx_line[s_rx_pos - 1] == '\r') {
                        s_rx_pos--;
                    }
                    s_rx_line[s_rx_pos] = '\0';
                    if (s_rx_pos > 0 && cb) {
                        cb(s_rx_line, s_rx_pos, ctx);
                    }
                }
                s_rx_pos = 0;
                s_rx_overflow = false;
            } else if (!s_rx_overflow) {
                if (s_rx_pos < PK_MAX_LINE_BYTES - 1) {
                    s_rx_line[s_rx_pos++] = ch;
                } else {
                    s_rx_overflow = true;
                }
            }
        }
        reads++;
        if (n < (int)sizeof(chunk)) {
            break;
        }
        // Yield after draining a full chunk so IDLE0 WDT is never starved under burst RX
        taskYIELD();
    }
}
