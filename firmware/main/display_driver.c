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
static int s_dma_idx = 0;
static int s_dma_pending = 0;

static void wait_one_dma_slot(void)
{
    xSemaphoreTake(s_dma_done_sem, portMAX_DELAY);
    s_dma_pending--;
}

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

    s_dma_done_sem = xSemaphoreCreateCounting(2, 0);
    if (!s_dma_done_sem) {
        ESP_LOGE(TAG, "Failed to create DMA semaphore");
        return false;
    }
    s_dma_idx = 0;
    s_dma_pending = 0;

    size_t fb_bytes = (size_t)LCD_WIDTH * LCD_HEIGHT * sizeof(uint16_t);
    s_fb[0] = alloc_frame_buffer(fb_bytes);
    s_fb[1] = alloc_frame_buffer(fb_bytes);
    s_dma_buf[0] = (uint16_t *)heap_caps_malloc(DMA_STRIP_BYTES, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
    s_dma_buf[1] = (uint16_t *)heap_caps_malloc(DMA_STRIP_BYTES, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);

    if (!s_fb[0] || !s_fb[1] || !s_dma_buf[0] || !s_dma_buf[1]) {
        ESP_LOGE(TAG, "Framebuffer / DMA allocation failed");
        for (int i = 0; i < 2; i++) {
            heap_caps_free(s_fb[i]);
            heap_caps_free(s_dma_buf[i]);
            s_fb[i] = NULL;
            s_dma_buf[i] = NULL;
        }
        vSemaphoreDelete(s_dma_done_sem);
        s_dma_done_sem = NULL;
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
    ESP_ERROR_CHECK(esp_lcd_panel_mirror(s_panel, false, true));
    // The visible 172 rows have 34 hidden rows on both ends of the 240-row GRAM axis.
    ESP_ERROR_CHECK(esp_lcd_panel_set_gap(s_panel, LCD_X_GAP, LCD_Y_GAP));

    // Flush clean black screen before enabling display and backlight
    const display_region_t full = {0, 0, LCD_WIDTH, LCD_HEIGHT};
    display_present(&full, 1);
    while (s_dma_pending > 0) {
        wait_one_dma_slot();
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

void display_present(const display_region_t *regions, size_t count)
{
    if (!s_panel || !regions || count == 0) return;

    const uint16_t *front = s_fb[s_back_idx];
    s_back_idx ^= 1;

    for (size_t i = 0; i < count; i++) {
        const display_region_t *r = &regions[i];
        if (r->x < 0 || r->y < 0 || r->w <= 0 || r->h <= 0 ||
            r->w > LCD_WIDTH - r->x || r->h > LCD_HEIGHT - r->y) continue;
        int strip_rows = DMA_STRIP_PIXELS / r->w;
        int y_end = r->y + r->h;
        for (int y = r->y; y < y_end; y += strip_rows) {
            int rows = y_end - y;
            if (rows > strip_rows) rows = strip_rows;

            if (s_dma_pending == 2) wait_one_dma_slot();

            uint16_t *dma = s_dma_buf[s_dma_idx];
            const uint16_t *src = &front[y * LCD_WIDTH + r->x];
            if (r->w == LCD_WIDTH) {
                bswap_copy_pixels(dma, src, (size_t)rows * LCD_WIDTH);
            } else {
                for (int row = 0; row < rows; row++) {
                    bswap_copy_pixels(dma + row * r->w, src + row * LCD_WIDTH, (size_t)r->w);
                }
            }
            if (esp_lcd_panel_draw_bitmap(s_panel, r->x, y, r->x + r->w, y + rows, dma) == ESP_OK) {
                s_dma_pending++;
                s_dma_idx ^= 1;
            }
        }
    }
}
