#!/usr/bin/env python3
"""
Host-side verification of PulseKey protocol vectors and the rendered scope fixture.
"""
from array import array
import json
import subprocess
import sys
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent


def check_scope_fixture(binary: Path) -> None:
    pixels = array("H")
    pixels.frombytes(subprocess.check_output([str(binary), "--scope-fixture"]))
    assert len(pixels) == 320 * 172

    def pixel(x: int, y: int) -> int:
        return pixels[y * 320 + x]

    def rgb565(r: int, g: int, b: int) -> int:
        return (r >> 3) << 11 | (g >> 2) << 5 | b >> 3

    side_rule = rgb565(14, 37, 45)
    assert all(pixel(244, y) == side_rule for y in range(172))
    assert all(pixel(319, y) == rgb565(8, 12, 16) for y in range(172))
    for separator in (50, 100):
        assert [pixel(x, separator) for x in range(8)] == [side_rule] * 4 + [0] * 4

    # The fixture ends at ecg_ms=3466, after crossing the right edge once.
    head = (3466 * 96 % 320_000) * 244 // 320_000
    for y0, y1 in ((2, 50), (51, 100), (101, 150)):
        assert sum(pixel(head, y) == 0xFFFF for y in range(y0, y1)) == 1
        assert all(pixel(x, y) == 0 for x in range(head + 1, head + 11) for y in range(y0 + 14, y1))
        assert all(pixel(5, y) != 0 for y in range(y0 + 3, y0 + 14))
        assert any(pixel(x, y) for x in range(60, 110) for y in range(y0 + 17, y0 + 22))

    assert pixel(265, 23) == rgb565(56, 189, 248)  # leftmost segment of 118
    assert pixel(303, 50) == rgb565(56, 189, 248)  # bottom segment of the 8
    print("ALL PYTHON SCOPE FRAMEBUFFER CHECKS PASSED")


def main() -> int:
    binary = Path(sys.argv[1])
    res = subprocess.run([str(binary)], capture_output=True, text=True, check=False)
    print(res.stdout, end="")
    if res.stderr:
        print(res.stderr, file=sys.stderr, end="")
    if res.returncode != 0:
        return res.returncode

    # Verify protocol.md example lines are strict valid UTF-8 NDJSON <= 512 bytes
    examples = [
        '{"t":"pulse","v":1,"agent":"Codex","state":"running","bpm":112,"amp":0.85,"color":"#10B981","dots":[2,1,0,0,0,0],"msg":"RUN: swift test"}',
        '{"t":"gate","v":1,"id":"req_001","agent":"Codex","rule":"force_push","cmd":"git push --force origin main","timeout_ms":30000}',
        '{"t":"gate_cancel","v":1,"id":"req_001","reason":"timeout"}',
        '{"t":"cfg","v":1,"brightness":80,"rgb":true,"hold_ms":1000}',
        '{"t":"ping","v":1,"ts":1733100000}',
        '{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}',
        '{"t":"btn","v":1,"action":"focus"}',
        '{"t":"gate_resp","v":1,"id":"req_001","decision":"approve","hold_ms":1020}',
        '{"t":"pong","v":1,"ts":1733100000,"fps":60}',
    ]
    for line in examples:
        raw = (line + "\n").encode("utf-8")
        assert len(raw) <= 512, f"Line exceeds 512 bytes: {line}"
        obj = json.loads(line)
        assert obj["v"] == 1
        assert "t" in obj

    protocol_doc = TESTS_DIR.parent.parent / "docs" / "protocol.md"
    multi = next(line for line in protocol_doc.read_text().splitlines() if line.startswith('{"t":"pulse"') and '"lanes"' in line)
    assert len((multi + "\n").encode("utf-8")) <= 512
    packet = json.loads(multi)
    assert packet["v"] == 1 and packet["ecg_ms"] == 150
    assert [lane["tag"] for lane in packet["lanes"]] == ["HYD-H", "SOL-H"]
    for lane in packet["lanes"]:
        assert lane["tag"].isascii() and len(lane["tag"]) <= 8
        assert 45 <= lane["bpm"] <= 180 and 0.1 <= lane["amp"] <= 1.0

    print("ALL PYTHON PROTOCOL VECTOR CHECKS PASSED")
    check_scope_fixture(binary)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
