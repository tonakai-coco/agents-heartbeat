#!/usr/bin/env bash
# Host-side hook checks that do not need the AtomS3 Lite.
# ATOM_PORT points at a missing device so the send path fails fast.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
cd "$here"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

export ATOM_PORT="/tmp/atoms3-led-missing-port-for-test"
chmod +x led.sh cursor-led.sh led_send.py test-hooks.sh 2>/dev/null || true

python3 -m py_compile led_send.py || fail "led_send.py does not compile"

# Helper must give up quickly when the port is missing.
start=$(python3 -c 'import time; print(time.monotonic())')
if python3 led_send.py led idle default 0 >/tmp/led-send-missing.out 2>/tmp/led-send-missing.err; then
  fail "led_send.py succeeded with a missing ATOM_PORT"
fi
end=$(python3 -c 'import time; print(time.monotonic())')
python3 -c "import sys; dt=float('$end')-float('$start'); sys.exit(0 if dt < 1.0 else 1)" \
  || fail "led_send.py took too long with a missing port"
pass "led_send.py missing port exits non-zero under 1s"

# Claude hook: drain JSON, keep going when the device is missing.
claude_json='{"session_id":"claude-sess-1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_use_id":"toolu_1"}'
start=$(python3 -c 'import time; print(time.monotonic())')
claude_out=$(printf '%s' "$claude_json" | ./led.sh tool)
claude_rc=$?
end=$(python3 -c 'import time; print(time.monotonic())')
[ "$claude_rc" -eq 0 ] || fail "led.sh exit $claude_rc"
[ -z "$claude_out" ] || fail "led.sh wrote stdout: $claude_out"
python3 -c "import sys; dt=float('$end')-float('$start'); sys.exit(0 if dt < 1.0 else 1)" \
  || fail "led.sh took too long with a missing port"
grep -q 'claude-led-wait-' led.sh || fail "led.sh lost dialog-marker logic"
pass "led.sh accepts Claude JSON with a missing port"

assert_cursor() {
  local name="$1" json="$2" expect="$3"
  local out rc start end
  start=$(python3 -c 'import time; print(time.monotonic())')
  set +e
  out=$(printf '%s' "$json" | ./cursor-led.sh)
  rc=$?
  set -e
  end=$(python3 -c 'import time; print(time.monotonic())')
  [ "$rc" -eq 0 ] || fail "$name exit $rc"
  python3 -c "import sys; dt=float('$end')-float('$start'); sys.exit(0 if dt < 1.0 else 1)" \
    || fail "$name took too long"
  printf '%s' "$out" | python3 -c '
import json, sys
raw = sys.stdin.read()
if raw.count("\n") > 1 or (raw.endswith("\n") and raw.count("\n") != 1):
    # Allow a single trailing newline only.
    if raw.strip() != raw.rstrip("\n") or raw.rstrip("\n").count("\n"):
        raise SystemExit("stdout is not a single JSON line: %r" % raw)
data = json.loads(raw)
if not isinstance(data, dict):
    raise SystemExit("stdout JSON is not an object")
if "permission" in data:
    raise SystemExit("stdout JSON contains permission: %r" % data)
text = raw.lower()
for banned in ("\"allow\"", "\"deny\"", "\"ask\""):
    if banned in text:
        raise SystemExit("stdout contains permission word %s" % banned)
expect = sys.argv[1]
if expect == "continue":
    if data != {"continue": True}:
        raise SystemExit("expected {\"continue\":true}, got %r" % data)
else:
    if data != {}:
        raise SystemExit("expected {{}}, got %r" % data)
' "$expect" || fail "$name stdout check failed: $out"
  pass "$name"
}

assert_cursor "sessionStart" \
  '{"conversation_id":"conv-1","hook_event_name":"sessionStart"}' empty
assert_cursor "beforeSubmitPrompt" \
  '{"conversation_id":"conv-1","hook_event_name":"beforeSubmitPrompt","prompt":"hi"}' continue
assert_cursor "preToolUse shell" \
  '{"conversation_id":"conv-1","hook_event_name":"preToolUse","tool_name":"Shell"}' empty
assert_cursor "preToolUse AskQuestion" \
  '{"conversation_id":"conv-1","hook_event_name":"preToolUse","tool_name":"AskQuestion"}' empty
assert_cursor "stop completed" \
  '{"conversation_id":"conv-1","hook_event_name":"stop","status":"completed"}' empty
assert_cursor "stop error" \
  '{"session_id":"sess-2","hook_event_name":"stop","status":"error"}' empty
assert_cursor "stop aborted" \
  '{"conversation_id":"conv-1","hook_event_name":"stop","status":"aborted"}' empty
assert_cursor "invalid json" '{not json' empty
assert_cursor "empty stdin" '' empty

# The same checker must reject a permission allow reply.
if printf '%s\n' '{"permission":"allow"}' | python3 -c '
import json, sys
raw = sys.stdin.read()
data = json.loads(raw)
if "permission" in data:
    raise SystemExit("permission present")
if data != {}:
    raise SystemExit("unexpected object")
' >/dev/null 2>&1; then
  fail "permission allow reply was accepted"
fi
pass "permission allow reply is rejected"

# Capture the serial line on a pseudo-terminal so mapping is checked without the board.
python3 - <<'PY' || fail "pty mapping checks failed"
import os, pty, select, subprocess, sys, time

ROOT = os.getcwd()

def capture(argv, stdin_text=""):
    master, slave = pty.openpty()
    env = os.environ.copy()
    env["ATOM_PORT"] = os.ttyname(slave)
    proc = subprocess.Popen(
        argv,
        cwd=ROOT,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
        text=True,
    )
    out, err = proc.communicate(stdin_text, timeout=2)
    buf = b""
    deadline = time.monotonic() + 0.5
    while time.monotonic() < deadline:
        ready, _, _ = select.select([master], [], [], 0.05)
        if not ready:
            if buf:
                break
            continue
        try:
            chunk = os.read(master, 256)
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
        if b"\n" in buf:
            break
    os.close(master)
    os.close(slave)
    line = buf.decode("ascii", "replace").strip()
    return proc.returncode, out, err, line

def expect_line(name, argv, stdin_text, prefix):
    rc, out, err, line = capture(argv, stdin_text)
    if rc != 0:
        raise SystemExit("%s exit %s stderr=%r" % (name, rc, err))
    if not line.startswith(prefix):
        raise SystemExit("%s wrote %r, expected prefix %r" % (name, line, prefix))
    print("PASS:", name, line)

expect_line(
    "claude AskUserQuestion maps to wait",
    ["./led.sh", "tool"],
    '{"session_id":"claude-sess-1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_use_id":"toolu_1"}',
    "led wait claude-sess-1 ",
)
expect_line(
    "cursor AskQuestion maps to wait",
    ["./cursor-led.sh"],
    '{"conversation_id":"conv-1","hook_event_name":"preToolUse","tool_name":"AskQuestion"}',
    "led wait cur-conv-1 ",
)
expect_line(
    "cursor prompt maps to tool",
    ["./cursor-led.sh"],
    '{"conversation_id":"conv-1","hook_event_name":"beforeSubmitPrompt","prompt":"hi"}',
    "led tool cur-conv-1 ",
)
expect_line(
    "cursor stop completed maps to done",
    ["./cursor-led.sh"],
    '{"conversation_id":"conv-1","hook_event_name":"stop","status":"completed"}',
    "led done cur-conv-1 ",
)
rc, out, err, line = capture(
    ["./cursor-led.sh"],
    '{"session_id":"sess-2","hook_event_name":"stop","status":"error"}',
)
if rc != 0:
    raise SystemExit("cursor stop error exit %s stderr=%r" % (rc, err))
if out.strip() != "{}":
    raise SystemExit("cursor stop error stdout %r" % out)
if not line.startswith("led err cur-sess-2 "):
    raise SystemExit("cursor stop error wrote %r, expected prefix %r" % (line, "led err cur-sess-2 "))
print("PASS: cursor stop error maps to err", line)
expect_line(
    "claude led.sh err maps to err",
    ["./led.sh", "err"],
    '{"session_id":"claude-err-1","hook_event_name":"StopFailure"}',
    "led err claude-err-1 ",
)
expect_line(
    "helper rgb line",
    ["python3", "led_send.py", "rgb", "0", "255", "0"],
    "",
    "rgb 0 255 0",
)

long_id = "x" * 80
rc, out, err, line = capture(
    ["./cursor-led.sh"],
    '{"conversation_id":"%s","hook_event_name":"sessionStart"}' % long_id,
)
parts = line.split()
if rc != 0 or len(parts) < 3 or len(parts[2]) != 47 or not parts[2].startswith("cur-"):
    raise SystemExit("sid truncate failed: %r" % line)
print("PASS: cursor sid truncated to 47", parts[2])
PY

rm -f "${TMPDIR:-/tmp}/claude-led-wait-claude-sess-1" "${TMPDIR:-/tmp}/claude-led-pending-claude-sess-1"
rm -f "${TMPDIR:-/tmp}/claude-led-wait-claude-err-1" "${TMPDIR:-/tmp}/claude-led-pending-claude-err-1"

# hook_fail_open: lock contention and a serial write failure after the port opens.
# Missing ATOM_PORT is already checked above. These paths must also give up,
# and the hooks must still exit 0 with permission-neutral JSON.
python3 - <<'PY' || fail "fail-open contention and write-failure checks failed"
import fcntl, json, os, pty, subprocess, time

ROOT = os.getcwd()
LOCK = os.path.join(os.environ.get("TMPDIR") or "/tmp", "atoms3-led.lock")
CLAUDE_JSON = '{"session_id":"claude-sess-1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_use_id":"toolu_1"}'
CURSOR_JSON = '{"session_id":"sess-2","hook_event_name":"stop","status":"error"}'

def permission_neutral(raw):
    data = json.loads(raw)
    if not isinstance(data, dict) or "permission" in data or data != {}:
        raise SystemExit("cursor stdout is not permission-neutral: %r" % raw)

def run(argv, env, stdin_text=""):
    start = time.monotonic()
    proc = subprocess.run(
        argv,
        cwd=ROOT,
        input=stdin_text,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
        text=True,
        timeout=3,
    )
    return proc.returncode, proc.stdout, proc.stderr, time.monotonic() - start

def assert_gave_up(name, dt):
    if dt < 0.8 or dt >= 2.0:
        raise SystemExit("%s returned in %.3fs, expected to give up near the 1s deadline" % (name, dt))

# Hold the serial lock so acquire_lock hits its deadline.
holder = os.open(LOCK, os.O_CREAT | os.O_RDWR, 0o644)
fcntl.flock(holder, fcntl.LOCK_EX)
try:
    env = os.environ.copy()
    rc, out, err, dt = run(["python3", "led_send.py", "led", "idle", "default", "0"], env)
    if rc == 0:
        raise SystemExit("led_send.py succeeded while the lock was held")
    assert_gave_up("led_send.py lock contention", dt)
    print("PASS: led_send.py lock contention exits non-zero", "dt=%.3f" % dt, err.strip())

    rc, out, err, dt = run(["./led.sh", "tool"], env, CLAUDE_JSON)
    if rc != 0 or out:
        raise SystemExit("led.sh under lock contention exit %s stdout=%r" % (rc, out))
    assert_gave_up("led.sh lock contention", dt)
    print("PASS: led.sh fails open under lock contention", "dt=%.3f" % dt)

    rc, out, err, dt = run(["./cursor-led.sh"], env, CURSOR_JSON)
    if rc != 0:
        raise SystemExit("cursor-led.sh under lock contention exit %s" % rc)
    permission_neutral(out)
    assert_gave_up("cursor-led.sh lock contention", dt)
    print("PASS: cursor-led.sh fails open under lock contention", "dt=%.3f" % dt)
finally:
    fcntl.flock(holder, fcntl.LOCK_UN)
    os.close(holder)

def fill_pty():
    master, slave = pty.openpty()
    name = os.ttyname(slave)
    flags = fcntl.fcntl(slave, fcntl.F_GETFL)
    fcntl.fcntl(slave, fcntl.F_SETFL, flags | os.O_NONBLOCK)
    filled = 0
    try:
        while filled < 2_000_000:
            n = os.write(slave, b"x" * 4096)
            if n <= 0:
                break
            filled += n
    except BlockingIOError:
        pass
    os.close(slave)
    if filled < 1024:
        os.close(master)
        raise SystemExit("could not fill pty buffer, wrote %s bytes" % filled)
    return master, name

def run_after_open(argv, stdin_text=""):
    master, name = fill_pty()
    env = os.environ.copy()
    env["ATOM_PORT"] = name
    try:
        return run(argv, env, stdin_text)
    finally:
        os.close(master)

rc, out, err, dt = run_after_open(["python3", "led_send.py", "led", "err", "probe", "0"])
if rc == 0:
    raise SystemExit("led_send.py succeeded after the port opened but the write failed")
assert_gave_up("led_send.py write failure", dt)
print("PASS: led_send.py write failure after open exits non-zero", "dt=%.3f" % dt, err.strip())

rc, out, err, dt = run_after_open(["./led.sh", "err"], CLAUDE_JSON)
if rc != 0 or out:
    raise SystemExit("led.sh under write failure exit %s stdout=%r" % (rc, out))
assert_gave_up("led.sh write failure", dt)
print("PASS: led.sh fails open under serial write failure", "dt=%.3f" % dt)

rc, out, err, dt = run_after_open(["./cursor-led.sh"], CURSOR_JSON)
if rc != 0:
    raise SystemExit("cursor-led.sh under write failure exit %s" % rc)
permission_neutral(out)
assert_gave_up("cursor-led.sh write failure", dt)
print("PASS: cursor-led.sh fails open under serial write failure", "dt=%.3f" % dt)
PY

echo "All host-side hook checks passed."

# If the real board answers status, led wait must show up in the next status.
unset ATOM_PORT
board_status=$(python3 led_send.py status 2>/dev/null || true)
if printf '%s\n' "$board_status" | grep -q '^state='; then
  wait_sid="test-hooks-wait"
  python3 led_send.py led wait "$wait_sid" 0 >/dev/null || fail "led wait send failed"
  after_wait=$(python3 led_send.py status) || fail "status after led wait failed"
  printf '%s\n' "$after_wait" | grep -q 'state=wait' || fail "status after led wait did not contain state=wait"
  python3 led_send.py led idle "$wait_sid" 0 >/dev/null || fail "restore idle after wait check failed"
  pass "board status contains state=wait after led wait"
else
  echo "SKIP: board absent"
fi
