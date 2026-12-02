#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAIN_DIR="$(cd "$SCRIPT_DIR/../main" && pwd)"

cc -std=c11 -Wall -Wextra -Werror -O2 \
  -I"$MAIN_DIR" \
  "$SCRIPT_DIR/test_firmware_logic.c" \
  "$MAIN_DIR/protocol.c" \
  "$MAIN_DIR/session_sm.c" \
  "$MAIN_DIR/ecg_synth.c" \
  "$MAIN_DIR/font_bitmap.c" \
  "$MAIN_DIR/ui_renderer.c" \
  "$MAIN_DIR/button_input.c" \
  -lm \
  -o "$SCRIPT_DIR/test_firmware_logic_bin"

trap 'rm -f "$SCRIPT_DIR/test_firmware_logic_bin"' EXIT
python3 "$SCRIPT_DIR/test_protocol_vectors.py"
