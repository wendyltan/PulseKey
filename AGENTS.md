# PulseKey

Read `/Volumes/ExtSSD/AGENTS.md` and `docs/protocol.md`. Policy invariants (opt-in empty enrollment, `SIGSTOP`/`SIGCONT`-only soft-freeze, no MITM/proxy/injection, no hardcoded proprietary remote tools) are enforced by `macos/Tests/PulseKeyCoreTests/PolicyGuardTests.swift` and `FreezeAndExclusionTests.swift`.

- Reuse `/Volumes/ExtSSD/Tools/分类/hardware/esp-idf-v5.5.5` and `espressif-idf54` (`idf5.5_py3.12_env`); never download duplicate SDKs into this repo.
- Follow native macOS SwiftUI restraint: avoid redundant secondary labels; let layout and live signals communicate state.
