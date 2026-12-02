#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

export IDF_PATH="${IDF_PATH:-/Volumes/ExtSSD/Tools/分类/hardware/esp-idf-v5.5.5}"
export IDF_TOOLS_PATH="${IDF_TOOLS_PATH:-/Volumes/ExtSSD/Tools/分类/hardware/espressif-idf54}"
export IDF_PYTHON_ENV_PATH="${IDF_PYTHON_ENV_PATH:-$IDF_TOOLS_PATH/python_env/idf5.5_py3.12_env}"
export ESP_ROM_ELF_DIR="${ESP_ROM_ELF_DIR:-$IDF_TOOLS_PATH/tools/esp-rom-elfs/20241011}"

export PATH="$IDF_PYTHON_ENV_PATH/bin:$IDF_TOOLS_PATH/tools/xtensa-esp-elf/esp-14.2.0_20260121/xtensa-esp-elf/bin:$IDF_TOOLS_PATH/tools/esp32ulp-elf/2.38_20240113/esp32ulp-elf/bin:$IDF_TOOLS_PATH/tools/openocd-esp32/v0.12.0-esp32-20260424/openocd-esp32/bin:$IDF_PATH/tools:$PATH"

if [ ! -f "$SCRIPT_DIR/sdkconfig" ]; then
    python "$IDF_PATH/tools/idf.py" set-target esp32s3
fi

python "$IDF_PATH/tools/idf.py" build
