#pragma once

#include <stdint.h>
#include <stdbool.h>

// Firmware identity
#define PULSEKEY_FW_VERSION       "0.1.0"
#define PULSEKEY_BOARD_ID         "waveshare-s3-1.47"

// Waveshare ESP32-S3-LCD-1.47 (USB-A, non-touch) ST7789 pinout
#define PIN_LCD_MOSI              45
#define PIN_LCD_SCLK              40
#define PIN_LCD_CS                42
#define PIN_LCD_DC                41
#define PIN_LCD_RST               39
#define PIN_LCD_BL                48

// Logical landscape resolution (physical 172x320 rotated 90 deg, 34px gap on 172-axis)
#define LCD_WIDTH                 320
#define LCD_HEIGHT                172
#define LCD_X_GAP                 0
#define LCD_Y_GAP                 34
#define LCD_SPI_HOST              1   // SPI2_HOST
#define LCD_SPI_PCLK_HZ           (40 * 1000 * 1000)

// Landscape scope, readout column, and status strip beneath the scope.
#define UI_SCOPE_W                244
#define UI_SCOPE_Y                2
#define UI_SCOPE_H                148
#define UI_SIDEBAR_X              UI_SCOPE_W
#define UI_STATUS_Y               (UI_SCOPE_Y + UI_SCOPE_H)

// Onboard WS2812 RGB LED
#define PIN_RGB_LED               38
#define RGB_RMT_RESOLUTION_HZ     (10 * 1000 * 1000)

// Physical BOOT button (active LOW, internal pull-up)
#define PIN_BOOT_BTN              0
#define BTN_DEBOUNCE_MS           25

// Frame pacing & timing
#define TARGET_FPS                60
#define STANDBY_BPM               58
#define HOST_TELEMETRY_TIMEOUT_MS 5000
#define HELLO_RETRY_INTERVAL_MS   2000

static inline unsigned frame_period_ticks(unsigned tick_rate, unsigned *remainder)
{
    // At 1 kHz the fractional tick schedule repeats 16, 17, 17 ms.
    unsigned ticks = tick_rate + *remainder;
    *remainder = ticks % TARGET_FPS;
    return ticks / TARGET_FPS;
}
