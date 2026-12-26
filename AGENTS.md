# Clawd Heartbeat — project context for coding agents

A physical Claude Code and Cursor status indicator: M5AtomS3 Lite firmware (PlatformIO/C++) + hook scripts. The LED shows session state through a 3D-printed figure's heart window. Host scripts talk to the board over USB serial.

## Helping the user

- First-time device setup → use the `setup` skill (interactive: flash, serial port, Claude Code hooks, Cursor hooks)
- Color/brightness tuning for their filament/case → use the `led-tuning` skill
- "Why is it red/white/off?" questions → read `docs/LIFECYCLE.md` first; most "bugs" are documented behaviors (Claude Code approval/interrupt are invisible to hooks; Cursor has no approval hook)

## Project map

- `src/main.cpp` — firmware: per-session state, priority aggregation (`wait > err > done > tool > idle`), all colors/timings, serial line parser
- `led_send.py` — host helper: find the Espressif USB port, lock, write one serial line
- `led.sh` — Claude Code hook script (copy lives at `~/.claude/led.sh` next to `led_send.py`): session_id extraction, AskUserQuestion→wait, dialog-wait marker, send timestamp, transcript watcher
- `cursor-led.sh` — Cursor hook script (copy lives at `~/.cursor/cursor-led.sh` next to `led_send.py`): permission-neutral JSON replies, `cur-` session prefix
- `cursor-hooks.example.json` — Cursor hook entries to merge into `~/.cursor/hooks.json`
- `led-test.sh` — manual testing (`status` / `states` / `rgb` / `ramp` / `coupon`) through `led_send.py`
- `led-demo.sh` — non-interactive animation playback (`states` / `story` / `wait-full`, `--solo` to stop other sessions overriding it)
- `test-hooks.sh` — host-side hook checks that do not need the board
- `docs/NOTES.md` — design decisions + empirically measured hook behavior (Japanese)
- `docs/LIFECYCLE.md` — event→LED mapping and hook blind spots (Japanese)

## Hard constraints (do not change casually)

- `platform = espressif32@6.9.0` is pinned — newer platforms break with Arduino core 3.x. If resolution fails, tell the user; do not bump
- `fastled/FastLED@3.7.8` is pinned — `^3.6.0` resolved to FastLED 3.10.6, which builds fine on this platform but the LED stops updating. If you change it, confirm by eye that `led-test.sh rgb` changes the color
- No `delay()` in `loop()` — animations are `millis()`-based; delay stalls serial handling
- Never commit device paths, serial numbers, credentials, or MAC addresses — personal values go in gitignored `docs/LOCAL.md`
- If both `led.sh` here and `~/.claude/led.sh` exist, keep them in sync when editing. Keep `led_send.py` beside the installed hook scripts

## Flashing & verification

```bash
pio run -t upload                 # auto-detects port; hold reset until the green LED lights if download mode fails
./led-test.sh status              # aggregated + per-session state from the device
./led-test.sh states              # replay all 5 states visually
./test-hooks.sh                   # hook stdout/exit checks without hardware
```

Serial port discovery uses Espressif USB VID `0x303A` and `/dev/cu.usbmodem*` on macOS. Override with `ATOM_PORT`. `pio device monitor` needs a TTY. Read serial with DTR and RTS false.

## Agent skills

### Issue tracker

Issues for this repo live in GitHub Issues. See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical triage roles use labels of the same names. See `docs/agents/triage-labels.md`.

### Domain docs

Layout is single-context. See `docs/agents/domain.md`.
