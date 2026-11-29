# Vendored Mac fixtures

Byte copies of artifacts from the Portty Mac repo, taken with `git show <tag>:<path>` (the Mac repo is read-only; nothing is edited or re-encoded). Two tag directories hold the same ten files each:

- `mac-v2.0.0/` from tag `v2.0.0`
- `mac-v2.0.1/` from tag `v2.0.1`

`FixtureParityTests` pins that the ten files are byte-identical across the two directories. Files added to one directory later (handwritten signalling lines from plan 01-09, live 2.0.1 captures from plan 01-05) are not part of that check.

## Provenance (sha256, first 16 hex characters)

| Tag | File | Source path in the Mac repo | sha256 |
|-----|------|-----------------------------|--------|
| v2.0.0 | `signal-v1.jsonl` | `internal/desktop/testdata/signal-v1.jsonl` | `b4df0080c144c200` |
| v2.0.0 | `signal-guest-v1.jsonl` | `internal/desktop/testdata/signal-guest-v1.jsonl` | `0d011f2742fdad53` |
| v2.0.0 | `input-v1.jsonl` | `internal/desktop/testdata/input-v1.jsonl` | `e0599c99b913dc11` |
| v2.0.0 | `ris-replay.json` | `frontend/src/lib/__tests__/fixtures/ris-replay.json` | `53ac3248b82d1f15` |
| v2.0.0 | `wrapped-replay.json` | `frontend/src/lib/__tests__/fixtures/wrapped-replay.json` | `3f810b79d540f55e` |
| v2.0.0 | `softwrap-replay.json` | `frontend/src/lib/__tests__/fixtures/softwrap-replay.json` | `4e3a91353c233583` |
| v2.0.0 | `charset-link-replay.json` | `frontend/src/lib/__tests__/fixtures/charset-link-replay.json` | `f0ee38cef6525826` |
| v2.0.0 | `preview-frames.json` | `frontend/src/lib/__tests__/fixtures/preview-frames.json` | `5b61826ca0acced3` |
| v2.0.0 | `path-click.json` | `frontend/src/lib/__tests__/fixtures/path-click.json` | `484edebe94a37b29` |
| v2.0.0 | `close_reasons.go.txt` | `internal/relay/close_reasons.go` | `70bcf00096206059` |
| v2.0.1 | `signal-v1.jsonl` | `internal/desktop/testdata/signal-v1.jsonl` | `b4df0080c144c200` |
| v2.0.1 | `signal-guest-v1.jsonl` | `internal/desktop/testdata/signal-guest-v1.jsonl` | `0d011f2742fdad53` |
| v2.0.1 | `input-v1.jsonl` | `internal/desktop/testdata/input-v1.jsonl` | `e0599c99b913dc11` |
| v2.0.1 | `ris-replay.json` | `frontend/src/lib/__tests__/fixtures/ris-replay.json` | `53ac3248b82d1f15` |
| v2.0.1 | `wrapped-replay.json` | `frontend/src/lib/__tests__/fixtures/wrapped-replay.json` | `3f810b79d540f55e` |
| v2.0.1 | `softwrap-replay.json` | `frontend/src/lib/__tests__/fixtures/softwrap-replay.json` | `4e3a91353c233583` |
| v2.0.1 | `charset-link-replay.json` | `frontend/src/lib/__tests__/fixtures/charset-link-replay.json` | `f0ee38cef6525826` |
| v2.0.1 | `preview-frames.json` | `frontend/src/lib/__tests__/fixtures/preview-frames.json` | `5b61826ca0acced3` |
| v2.0.1 | `path-click.json` | `frontend/src/lib/__tests__/fixtures/path-click.json` | `484edebe94a37b29` |
| v2.0.1 | `close_reasons.go.txt` | `internal/relay/close_reasons.go` | `70bcf00096206059` |

## Hand-written (not vendored)

| Directory | File | Source | sha256 |
|-----------|------|--------|--------|
| `mac-v2.0.1/` | `handwritten-signal.jsonl` | hand-written from `internal/desktop/manager.go` at v2.0.1 (msgAnswer, msgSize, msgPong, msgError and the `inbound` offer and ping fields, lines 113-163), **not recorded from a Mac** | `c8e1669a184d0444` |

The frozen signalling fixtures lack offer, answer, ping, pong, size and error lines; this file adds one of each in the same `{"name","dir","valid","wire"}` format, for `SignalFixtureTests` (plan 01-09). It is not in `FixtureParityTests` and has no v2.0.0 copy.

`close_reasons.go.txt` is a byte copy of the Go source; the `.txt` suffix marks it as test data. `RelayFrameTests` reads the three `CloseReason*` literals from it at test time.

## What changed between v2.0.0 and v2.0.1

`git -C ~/dev/portty diff --stat v2.0.0 v2.0.1 -- internal/relay internal/desktop internal/webserver frontend/src/lib`, verbatim:

```
 internal/desktop/unlock.go      | 17 ++++++--
 internal/desktop/unlock_test.go | 90 ++++++++++++++++++++++++++++++++++++++---
 2 files changed, 97 insertions(+), 10 deletions(-)
```

Only unlock retry timing changed. Nothing under `internal/relay`, `internal/webserver` or `frontend/src/lib` differs, so the live 2.0.1 terminal captures that plan 01-05 adds also stand for v2.0.0 terminal frames.

## Claim flag confirmation

The resize claim is bit 0 of payload byte 4 of a `0x11` frame, i.e. a sixth byte `0x01` after the five-byte report (`ResizeClaim byte = 0x01` and `ParseResize`: `claim = len(payload) >= 5 && payload[4]&ResizeClaim != 0`, `internal/relay/protocol.go` lines 72-88). Confirmed by reading `protocol.go` at both `v2.0.0` and `v2.0.1` (identical: no diff under `internal/relay`). `ClientFrame.claimResize(cols: 80, rows: 24)` is `[0x11,0x00,0x50,0x00,0x18,0x01]` and `reportResize` omits the sixth byte; both are pinned in `RelayFrameTests`. This settles the ROADMAP note to confirm the claim wire rule.

## Who reads what

- `signal-v1.jsonl`, `signal-guest-v1.jsonl`: decoded by plan 01-09 (desktop signalling).
- `input-v1.jsonl`: vendored and parity-checked only. There is no consumer until a native WebRTC viewer exists (no encoder without a consumer).
- `ris-replay.json`, `wrapped-replay.json`, `softwrap-replay.json`, `charset-link-replay.json`: replay streams for `ResumeTrackerTests` here and the SwiftTerm rendering test in plan 01-10.
- `preview-frames.json`, `path-click.json`: 0x21 and 0x20 frame decoding in `RelayFrameTests`; the replay meta frame in `path-click.json` is the first frame of every reconstructed replay.
- `close_reasons.go.txt`: close-reason literals for `TerminalCloseVerdict`.
