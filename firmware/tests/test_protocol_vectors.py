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


def rgb565(r: int, g: int, b: int) -> int:
    return (r >> 3) << 11 | (g >> 2) << 5 | b >> 3


def check_scope_fixture(binary: Path) -> None:
    pixels = array("H")
    pixels.frombytes(subprocess.check_output([str(binary), "--scope-fixture"]))
    assert len(pixels) == 320 * 172

    def pixel(x: int, y: int) -> int:
        return pixels[y * 320 + x]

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


def check_welcome_vectors(binary: Path) -> None:
    vectors = [
        ({"welcome": "Hello Wendy, Welcome back"}, "Hello Wendy, Welcome back"),
        ({"welcome": ""}, ""),
        ({"welcome": "x" * 49}, "x" * 48),
        ({"welcome": "中\x00\n🐟AB\t\x7f\u00a0~"}, "AB~"),
        ({"welcome": 'A "quote" / \\ escape'}, 'A "quote" / \\ escape'),
        ({"welcome": None, "rgb": True}, "-absent-"),
        ({"brightness": 80}, "-absent-"),
    ]
    for fields, expected in vectors:
        for ensure_ascii in (False, True):
            line = json.dumps({**fields, "t": "cfg", "v": 1}, ensure_ascii=ensure_ascii) + "\n"
            result = subprocess.check_output([str(binary), "--cfg-welcome", line], text=True)
            assert result == expected + "\n", (line, result)
    print("ALL PYTHON WELCOME PROTOCOL VECTORS PASSED")


def check_welcome_fixtures(binary: Path) -> None:
    width, height = 320, 172
    phosphor = rgb565(152, 255, 208)

    def framebuffer(text: str) -> array:
        packet = json.dumps({"t": "cfg", "welcome": text}) + "\n"
        pixels = array("H")
        pixels.frombytes(subprocess.check_output([str(binary), "--welcome-fixture", packet]))
        assert len(pixels) == width * height
        return pixels

    def phosphor_rows(pixels: array) -> list[int]:
        return [y for y in range(height) if phosphor in pixels[y * width:(y + 1) * width]]

    short = framebuffer("WW")
    corner = rgb565(16, 52, 51)
    assert all(short[y * width + x] == corner for x in (12, 307) for y in (12, 159))
    assert short[0] == 0 and short[3 * width] == rgb565(0, 8, 8)
    assert rgb565(93, 160, 149) in short[25 * width:32 * width]
    assert phosphor_rows(short) == list(range(79, 93))
    assert [x for x in range(width) if any(short[y * width + x] == phosphor for y in range(79, 93))] == (
        list(range(149, 159)) + list(range(160, 170))
    )

    wrapped = framebuffer("W" * 12 + " " + "M" * 20)
    assert phosphor_rows(wrapped) == list(range(69, 83)) + list(range(89, 103))
    for start, count in ((69, 12), (89, 20)):
        glyphs = [x for x in range(width) if any(wrapped[y * width + x] == phosphor for y in range(start, start + 14))]
        left = (width - (count * 11 - 1)) // 2
        assert (glyphs[0], glyphs[-1]) == (left, left + count * 11 - 2)

    assert phosphor_rows(framebuffer("W" * 48)) == phosphor_rows(wrapped)
    truncated = framebuffer("A " + "W" * 46)
    for x in (268, 279, 290):
        assert truncated[101 * width + x] == phosphor  # Final three dots.
        assert phosphor not in [truncated[y * width + x] for y in range(89, 99)]
    empty = framebuffer("")
    assert not phosphor_rows(empty)
    assert empty[25 * width + 244] == rgb565(14, 37, 45)
    print("ALL PYTHON WELCOME FRAMEBUFFER CHECKS PASSED")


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
    check_welcome_vectors(binary)
    check_welcome_fixtures(binary)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
