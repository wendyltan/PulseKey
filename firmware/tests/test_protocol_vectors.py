#!/usr/bin/env python3
"""
Host-side verification of PulseKey firmware NDJSON protocol handling & edge cases.
"""
import json
import subprocess
import sys
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
CLI_BIN = TESTS_DIR / "test_firmware_logic_bin"


def main() -> int:
    if not CLI_BIN.exists():
        print(f"Missing compiled binary {CLI_BIN}", file=sys.stderr)
        return 1

    res = subprocess.run([str(CLI_BIN)], capture_output=True, text=True, check=False)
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
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
