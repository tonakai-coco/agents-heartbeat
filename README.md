# Clawd Heartbeat

*[日本語版はこちら / Japanese version](README.ja.md)*

A physical status indicator for [Claude Code](https://claude.com/claude-code) and Cursor, driven by a single LED on an M5AtomS3 Lite. Even when you're not looking at the terminal, you can tell at a glance whether the agent is **working**, **blocked waiting for you**, or **done**.

**No electronics skills needed.** No soldering, no wiring. Buy an M5AtomS3 Lite, flash it, drop it in the printed shell, and connect it over USB.

Put it inside a 3D-printed Clawd figure with a dead-front heart window, and you get a desk companion whose heart beats while the agent works and pounds red when it needs you.

![Clawd Heartbeat showing four states](docs/img/thumbnail.jpg)

```
Claude Code / Cursor hooks ──USB serial──> M5AtomS3 Lite ──> FastLED ──> WS2812C
```

Supplementary docs (currently in Japanese):

- [`LIFECYCLE.md`](docs/LIFECYCLE.md) — how hook events map to LED states, including the blind spots
- [`NOTES.md`](docs/NOTES.md) — design decision log and empirically measured hook behavior
- [`HANDOFF.md`](docs/HANDOFF.md) — design rationale and rejected alternatives

## LED states

| State | Appearance | Trigger (hook) |
| :--- | :--- | :--- |
| `idle` | Blue, steady (1/2 brightness) | Session start / session end |
| `tool` | White breathing (1.5 s cycle). Reads as pink through an orange case | Prompt submit / tool use |
| `wait` | Red 400 ms blink for 30 s, then steady red (idle after 10 min) | Claude Code PermissionRequest / AskUserQuestion. Cursor AskQuestion / AskUserQuestion |
| `done` | Green 150 ms blink for 6 s | Turn completed |
| `err` | Red fast blink (120 ms) | Turn failed |
| rainbow | Rainbow swirl for 10 s, then back to the current state | Pressing the front button |
| off | Auto-off 30 min after the last request; any request wakes it | — |

![The heart cycling through idle, working, waiting for approval, and done](docs/img/demo.gif)

*Idle → working → **waiting for your approval** → back to work → done. (Recorded with `./led-demo.sh clip`.)*

Note on the pink heart: `tool` drives the LED white, but orange PLA absorbs green strongly, so what comes through the heart window is red + blue — a pink/magenta glow. With a different filament color, expect a different shade (the `led-tuning` skill helps you re-pick colors).

**Multi-session support**: the firmware tracks state per session (up to 8) and aggregates with priority `wait > err > done > tool > idle`. If any session is waiting, the LED blinks red no matter what the others are doing. Sessions expire after 10 minutes without updates. Cursor session IDs are prefixed with `cur-` so they cannot collide with Claude Code session IDs.

**Cursor wait gap**: Cursor has no PermissionRequest hook. The LED does not turn red for ordinary Cursor tool-approval dialogs. It turns red only when Cursor calls AskQuestion or AskUserQuestion.

## Hardware

- M5AtomS3 Lite (ESP32-S3FN8), onboard WS2812C × 1 (GPIO35)
- Front button on GPIO41, active low
- USB Type-C native USB, always powered
- No additional components

Atom Lite serial was rejected earlier because that board's USB-UART chip resets the MCU when the host opens the port (DTR/RTS). AtomS3 Lite has no such converter. On the unit used for this change, opening and closing the serial port left the firmware uptime running.

## Setup

### The easy way: let Claude Code do it

This repo ships with a `CLAUDE.md` and two skills. Clone it, open Claude Code inside, and just say:

> **"set this up"** — walks you through flashing, confirming the serial port, and installing the Claude Code and Cursor hooks
>
> **"the green looks dim through my case"** (or any color/brightness complaint) — the `led-tuning` skill measures translucency with your actual filament and adjusts colors iteratively

The manual steps below are the same procedure.

### 1. Build and flash

Requirement: [PlatformIO Core CLI](https://platformio.org/) (`brew install platformio`) and Python 3.

```bash
pio run -t upload
```

If the board won't enter download mode, hold the reset button until the internal green LED lights, then release it.

`platform = espressif32@6.9.0` is pinned on purpose. Do not bump it casually (see docs/NOTES.md).

Confirm the serial port after flashing:

```bash
ls /dev/cu.usbmodem*
```

The host helper finds an Espressif USB device (VID `0x303A`) on `/dev/cu.usbmodem*`. Set `ATOM_PORT` to override the path. Do not commit a device path or serial number.

### 2. Claude Code hook setup

Copy [`led.sh`](led.sh) and [`led_send.py`](led_send.py) next to each other:

```bash
cp led.sh led_send.py ~/.claude/ && chmod +x ~/.claude/led.sh ~/.claude/led_send.py
```

`led.sh` looks for `led_send.py` beside itself first. Keep those two files together.

led.sh is more than a serial writer (details in docs/NOTES.md):

- Extracts `session_id` from the hook JSON on stdin and reports state per session
- Converts AskUserQuestion (choice dialog) display into `wait`
- While a dialog is awaiting your answer, keeps a marker file so that tool events from subagents cannot overwrite the red
- While a dialog is open, tails the session transcript to catch denials and Ctrl+C interrupts
- Attaches a millisecond send timestamp so the device can drop out-of-order updates from async hooks

Merge the following into `hooks` in `~/.claude/settings.json` (`"async": true` on every event is required). Do not replace the whole file:

```json
{
  "hooks": {
    "SessionStart":      [{ "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh idle", "async": true }] }],
    "UserPromptSubmit":  [{ "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh tool", "async": true }] }],
    "PreToolUse":        [{ "matcher": "*", "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh tool", "async": true }] }],
    "PostToolUse":       [{ "matcher": "*", "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh tool", "async": true }] }],
    "PostToolUseFailure": [{ "matcher": "*", "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh tool", "async": true }] }],
    "PermissionRequest": [{ "matcher": "*", "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh wait", "async": true }] }],
    "PermissionDenied":  [{ "matcher": "*", "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh idle", "async": true }] }],
    "Stop":              [{ "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh done", "async": true }] }],
    "StopFailure":       [{ "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh err", "async": true }] }],
    "SessionEnd":        [{ "hooks": [{ "type": "command", "command": "$HOME/.claude/led.sh idle", "async": true }] }]
  }
}
```

Restart Claude Code and confirm the hooks are loaded with `/hooks`.

### 3. Cursor hook setup

Copy [`cursor-led.sh`](cursor-led.sh) and [`led_send.py`](led_send.py) next to each other:

```bash
mkdir -p ~/.cursor
cp cursor-led.sh led_send.py ~/.cursor/ && chmod +x ~/.cursor/cursor-led.sh ~/.cursor/led_send.py
```

Merge the entries from [`cursor-hooks.example.json`](cursor-hooks.example.json) into `~/.cursor/hooks.json`. Do not replace the whole file. `cursor-led.sh` always prints JSON and never returns `permission` allow, deny, or ask.

## FAQ — known behaviors

Claude Code's hooks do not report dialog *answers* or *interruptions*, so the following are accepted as-is. See [LIFECYCLE.md](docs/LIFECYCLE.md) for the full picture.

**Q. I approved (Yes) but it's still red**
No event fires at the moment of approval. The next signal is the *completion* of the approved command, so the red lasts exactly as long as the command runs.

**Q. I denied (No) / hit Ctrl+C, but it's still red**
Denial and interruption fire no hook event at all. led.sh watches the session transcript while a dialog is open and clears the red within a few seconds of a denial or interrupt.

**Q. Cursor asked me to approve a tool, but the LED stayed white**
Cursor has no approval hook. The LED turns red for Cursor only on AskQuestion / AskUserQuestion.

**Q. It keeps breathing white after the turn should be over**
Another concurrently open session is probably working. Run `./led-test.sh status` to see which session holds which state. Leftover manual test sends expire after 2 minutes.

**Q. Nothing is lit**
It auto-offs 30 minutes after the last event. Any event wakes it.

## Serial protocol

One newline-terminated line per command:

| Line | Description |
| :--- | :--- |
| `led <state> <sid> <ts>` | Report state. `state` is idle/tool/wait/done/err. `sid` is at most 47 characters. `ts` is milliseconds; `0` means apply anyway. Older `ts` values are rejected as `stale` |
| `rgb <r> <g> <b>` | Light an arbitrary color directly (returns to normal on the next `led` or after 10 min) |
| `status` | Aggregated state, session count, uptime, and per-session lines |

Host scripts call `led_send.py`. That helper finds the port, takes a lock file, opens the port with DTR and RTS false, writes one line, and closes. There is no daemon.

## LED testing

```bash
./led-test.sh coupon        # translucency test for case material (interactive; run in a real terminal)
./led-test.sh states        # replay the 5 states in order
./led-test.sh rgb 0 255 0   # light an arbitrary color
./led-test.sh ramp 0 255 0  # ramp a color through 8 brightness steps
./led-test.sh status        # check device state
./led-test.sh off           # back to idle
./test-hooks.sh             # host-side hook checks that do not need the board
```

For filming or a quick visual check, `led-demo.sh` plays the animations automatically:

```bash
./led-demo.sh                  # all five states in sequence
./led-demo.sh clip             # 16 s sequence tuned for video/GIF
./led-demo.sh story            # realistic flow: working → permission → approved → done
./led-demo.sh wait-full        # shows the wait blink → steady transition at 30 s
./led-demo.sh states --solo    # silence other sessions so playback isn't overridden
./led-demo.sh states --loop --lead 10
```

## Troubleshooting

| Symptom | Fix |
| :--- | :--- |
| Won't enter download mode | Hold reset until the green LED lights, then release |
| `led-test.sh status` cannot find the device | Plug in the AtomS3 Lite and check `ls /dev/cu.usbmodem*`. Override with `ATOM_PORT` if needed |
| No red on Claude Code permission prompts | Check `/hooks` shows PermissionRequest loaded |
| No red on Cursor permission prompts | Expected. Cursor has no approval hook |
| Claude Code feels slow | Verify `async: true` on hooks. The serial helper gives up within about 1 second |
| Cursor tool is blocked after installing the hook | Confirm `cursor-led.sh` prints only `{}` or `{"continue":true}` and never a `permission` field |
| `pio device monitor` fails | It needs a TTY. Read serial with DTR and RTS false |

## Case

The case is a pixel-art Clawd figure with a dead-front heart window: a 0.4 mm orange PLA skin printed as part of the body, with an 8–10 mm air gap to the LED. STL: [MakerWorld](https://makerworld.com/ja/models/3159586-clawd-heartbeat).

## License & disclaimer

Code is [MIT licensed](LICENSE). This is an **unofficial fan project** — not affiliated with, endorsed by, or sponsored by Anthropic. "Claude", "Claude Code", and the Clawd character belong to Anthropic.
