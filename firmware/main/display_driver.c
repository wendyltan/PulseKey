#include "display_driver.h"
#include "board_config.h"

#include <string.h>
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "driver/spi_master.h"
#include "esp_heap_caps.h"
#include "esp_lcd_panel_io.h"
#include "esp_lcd_panel_ops.h"
#include "esp_lcd_panel_vendor.h"
#include "esp_log.h"

static const char *TAG = "display";

#define DMA_STRIP_ROWS      44
#define DMA_STRIP_PIXELS    (LCD_WIDTH * DMA_STRIP_ROWS)
#define DMA_STRIP_BYTES     (DMA_STRIP_PIXELS * sizeof(uint16_t))

#define LEDC_BL_TIMER       LEDC_TIMER_0
#define LEDC_BL_MODE        LEDC_LOW_SPEED_MODE
#define LEDC_BL_CHANNEL     LEDC_CHANNEL_0
#define LEDC_BL_RES_BITS    LEDC_TIMER_10_BIT
#define LEDC_BL_MAX_DUTY    ((1 << 10) - 1)

static esp_lcd_panel_handle_t s_panel = NULL;
static esp_lcd_panel_io_handle_t s_io = NULL;
static uint16_t *s_fb[2] = {NULL, NULL};
static int s_back_idx = 0;

static uint16_t *s_dma_buf[2] = {NULL, NULL};
static SemaphoreHandle_t s_dma_done_sem = NULL;
static bool s_dma_in_flight = false;

static bool IRAM_ATTR on_color_trans_done(esp_lcd_panel_io_handle_t panel_io,
                                          esp_lcd_panel_io_event_data_t *edata,
                                          void *user_ctx)
{
    BaseType_t woken = pdFALSE;
    if (s_dma_done_sem) {
        xSemaphoreGiveFromISR(s_dma_done_sem, &woken);
    }
    return woken == pdTRUE;
}

static void backlight_init(void)
{
    ledc_timer_config_t timer_cfg = {
        .speed_mode = LEDC_BL_MODE,
        .duty_resolution = LEDC_BL_RES_BITS,
        .timer_num = LEDC_BL_TIMER,
        .freq_hz = 20000,
        .clk_cfg = LEDC_AUTO_CLK,
    };
    ESP_ERROR_CHECK(ledc_timer_config(&timer_cfg));

    ledc_channel_config_t chan_cfg = {
        .gpio_num = PIN_LCD_BL,
        .speed_mode = LEDC_BL_MODE,
        .channel = LEDC_BL_CHANNEL,
        .intr_type = LEDC_INTR_DISABLE,
        .timer_sel = LEDC_BL_TIMER,
        .duty = 0,
        .hpoint = 0,
    };
    ESP_ERROR_CHECK(ledc_channel_config(&chan_cfg));
}

void display_set_brightness(uint8_t percent)
{
    if (percent < 10) percent = 10;
    if (percent > 100) percent = 100;
    uint32_t duty = (uint32_t)((percent * LEDC_BL_MAX_DUTY) / 100U);
    ledc_set_duty(LEDC_BL_MODE, LEDC_BL_CHANNEL, duty);
    ledc_update_duty(LEDC_BL_MODE, LEDC_BL_CHANNEL);
}

static uint16_t *alloc_frame_buffer(size_t bytes)
{
    uint16_t *ptr = (uint16_t *)heap_caps_malloc(bytes, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!ptr) {
        ptr = (uint16_t *)heap_caps_malloc(bytes, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    }
    if (ptr) {
        memset(ptr, 0, bytes);
    }
    return ptr;
}

bool display_driver_init(void)
{
    backlight_init();

    s_dma_done_sem = xSemaphoreCreateBinary();
    if (!s_dma_done_sem) {
        ESP_LOGE(TAG, "Failed to create DMA semaphore");
        return false;
    }

    size_t fb_bytes = (size_t)LCD_WIDTH * LCD_HEIGHT * sizeof(uint16_t);
    s_fb[0] = alloc_frame_buffer(fb_bytes);
    s_fb[1] = alloc_frame_buffer(fb_bytes);
    s_dma_buf[0] = (uint16_t *)heap_caps_malloc(DMA_STRIP_BYTES, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
    s_dma_buf[1] = (uint16_t *)heap_caps_malloc(DMA_STRIP_BYTES, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);

    if (!s_fb[0] || !s_fb[1] || !s_dma_buf[0] || !s_dma_buf[1]) {
        ESP_LOGE(TAG, "Framebuffer / DMA allocation failed");
        return false;
    }

    spi_bus_config_t buscfg = {
        .sclk_io_num = PIN_LCD_SCLK,
        .mosi_io_num = PIN_LCD_MOSI,
        .miso_io_num = -1,
        .quadwp_io_num = -1,
        .quadhd_io_num = -1,
        .max_transfer_sz = DMA_STRIP_BYTES + 64,
    };
    ESP_ERROR_CHECK(spi_bus_initialize((spi_host_device_t)LCD_SPI_HOST, &buscfg, SPI_DMA_CH_AUTO));

    esp_lcd_panel_io_spi_config_t io_config = {
        .dc_gpio_num = PIN_LCD_DC,
        .cs_gpio_num = PIN_LCD_CS,
        .pclk_hz = LCD_SPI_PCLK_HZ,
        .lcd_cmd_bits = 8,
        .lcd_param_bits = 8,
        .spi_mode = 0,
        .trans_queue_depth = 2,
        .on_color_trans_done = on_color_trans_done,
    };
    ESP_ERROR_CHECK(esp_lcd_new_panel_io_spi((esp_lcd_spi_bus_handle_t)LCD_SPI_HOST, &io_config, &s_io));

    esp_lcd_panel_dev_config_t panel_config = {
        .reset_gpio_num = PIN_LCD_RST,
        .rgb_ele_order = LCD_RGB_ELEMENT_ORDER_RGB,
        .bits_per_pixel = 16,
    };
    ESP_ERROR_CHECK(esp_lcd_new_panel_st7789(s_io, &panel_config, &s_panel));
    ESP_ERROR_CHECK(esp_lcd_panel_reset(s_panel));
    ESP_ERROR_CHECK(esp_lcd_panel_init(s_panel));
    ESP_ERROR_CHECK(esp_lcd_panel_invert_color(s_panel, true));
    ESP_ERROR_CHECK(esp_lcd_panel_swap_xy(s_panel, true));
    ESP_ERROR_CHECK(esp_lcd_panel_mirror(s_panel, true, false));
    ESP_ERROR_CHECK(esp_lcd_panel_set_gap(s_panel, LCD_X_GAP, LCD_Y_GAP));

    // Flush clean black screen before enabling display and backlight
    display_present_rows(0, LCD_HEIGHT);
    if (s_dma_in_flight) {
        xSemaphoreTake(s_dma_done_sem, pdMS_TO_TICKS(100));
        s_dma_in_flight = false;
    }

    ESP_ERROR_CHECK(esp_lcd_panel_disp_on_off(s_panel, true));
    display_set_brightness(80);
    return true;
}

uint16_t *display_get_back_buffer(void)
{
    return s_fb[s_back_idx];
}

static inline void bswap_copy_pixels(uint16_t *dst, const uint16_t *src, size_t count)
{
    // Swap RGB565 bytes for ST7789 big-endian SPI stream (32-bit paired fast path)
    size_t i = 0;
    if ((((uintptr_t)dst | (uintptr_t)src) & 3U) == 0) {
        const uint32_t *src32 = (const uint32_t *)src;
        uint32_t *dst32 = (uint32_t *)dst;
        size_t pairs = count >> 1;
        for (size_t p = 0; p < pairs; p++) {
            uint32_t v = src32[p];
            dst32[p] = ((v & 0x00FF00FFU) << 8) | ((v & 0xFF00FF00U) >> 8);
        }
        i = pairs << 1;
    }
    for (; i < count; i++) {
        uint16_t px = src[i];
        dst[i] = (uint16_t)((px << 8) | (px >> 8));
    }
}

void display_present_rows(int y_start, int y_end)
{
    if (!s_panel) return;
    if (y_start < 0) y_start = 0;
    if (y_end > LCD_HEIGHT) y_end = LCD_HEIGHT;
    if (y_start >= y_end) return;

    const uint16_t *front = s_fb[s_back_idx];
    // Swap back index immediately so next frame renders into the opposite buffer cleanly
    s_back_idx ^= 1;

    int dma_idx = 0;
    for (int y = y_start; y < y_end; y += DMA_STRIP_ROWS) {
        int rows = y_end - y;
        if (rows > DMA_STRIP_ROWS) rows = DMA_STRIP_ROWS;

        // Wait for any previous DMA chunk using this ping-pong slot before overwriting
        if (s_dma_in_flight) {
            xSemaphoreTake(s_dma_done_sem, pdMS_TO_TICKS(100));
            s_dma_in_flight = false;
        }

        bswap_copy_pixels(s_dma_buf[dma_idx], &front[y * LCD_WIDTH], (size_t)rows * LCD_WIDTH);
        s_dma_in_flight = true;
        esp_lcd_panel_draw_bitmap(s_panel, 0, y, LCD_WIDTH, y + rows, s_dma_buf[dma_idx]);
        dma_idx ^= 1;
    }

    if (s_dma_in_flight) {
        xSemaphoreTake(s_dma_done_sem, pdMS_TO_TICKS(100));
        s_dma_in_flight = false;
    }

    // Keep back buffer synchronized on top/bottom bars so partial scope updates preserve them
    memcpy(s_fb[s_back_idx], front, (size_t)LCD_WIDTH * UI_TOP_BAR_H * sizeof(uint16_t));
    memcpy(&s_fb[s_back_idx][UI_BOT_BAR_Y * LCD_WIDTH],
           &front[UI_BOT_BAR_Y * LCD_WIDTH],
           (size_t)LCD_WIDTH * UI_BOT_BAR_H * sizeof(uint16_t));
}
