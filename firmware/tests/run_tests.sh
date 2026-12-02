#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAIN_DIR="$(cd "$SCRIPT_DIR/../main" && pwd)"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pulsekey-tests.XXXXXX")"
TEST_BIN="$BUILD_DIR/test_firmware_logic"
trap 'rm -rf -- "$BUILD_DIR"' EXIT

flags=(-O2)
if [ "${SANITIZE:-0}" = 1 ]; then
  flags=(-O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer)
fi

"${CC:-cc}" -std=c11 -Wall -Wextra -Werror "${flags[@]}" \
  -I"$MAIN_DIR" \
  "$SCRIPT_DIR/test_firmware_logic.c" \
  "$MAIN_DIR/protocol.c" \
  "$MAIN_DIR/session_sm.c" \
  "$MAIN_DIR/ecg_synth.c" \
  "$MAIN_DIR/font_bitmap.c" \
  "$MAIN_DIR/ui_renderer.c" \
  "$MAIN_DIR/button_input.c" \
  -lm \
  -o "$TEST_BIN"

python3 "$SCRIPT_DIR/test_protocol_vectors.py" "$TEST_BIN"
