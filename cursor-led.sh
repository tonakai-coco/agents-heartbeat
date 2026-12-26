#!/usr/bin/env bash
# Cursor hook → AtomS3 Lite へシリアルで状態を送る
# - stdin の hook JSON を必ず読み切る
# - conversation_id、なければ session_id を使い、cur- を付けて 47 文字に切る
# - 権限の allow / deny / ask は返さない。stdout は JSON だけ
# - デバイスが無くても 1 秒以内に終わる
# - 送信ヘルパ led_send.py は、このスクリプトと同じディレクトリを先に探す

here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
input=$(cat)

reply='{}'
event=""
state=""
sid=""

parsed=$(printf '%s' "$input" | python3 -c '
import json, sys

raw = sys.stdin.read()
reply = "{}"
event = ""
state = ""
sid = ""
try:
    data = json.loads(raw) if raw.strip() else {}
except json.JSONDecodeError:
    data = {}

if isinstance(data, dict):
    event = str(data.get("hook_event_name") or "")
    conv = data.get("conversation_id") or data.get("session_id") or "default"
    sid = ("cur-" + str(conv).replace(" ", ""))[:47]
    tool = str(data.get("tool_name") or "")
    status = str(data.get("status") or "")

    if event == "beforeSubmitPrompt":
        reply = "{\"continue\":true}"
        state = "tool"
    elif event in ("sessionStart", "sessionEnd"):
        state = "idle"
    elif event in ("preToolUse", "postToolUse", "postToolUseFailure"):
        if event == "preToolUse" and tool in ("AskQuestion", "AskUserQuestion"):
            state = "wait"
        else:
            state = "tool"
    elif event == "stop":
        if status == "completed":
            state = "done"
        elif status == "error":
            state = "err"
        elif status == "aborted":
            state = "idle"

print(reply)
print(event)
print(state)
print(sid)
' 2>/dev/null) || parsed=""

if [ -n "$parsed" ]; then
  reply=$(printf '%s\n' "$parsed" | sed -n '1p')
  event=$(printf '%s\n' "$parsed" | sed -n '2p')
  state=$(printf '%s\n' "$parsed" | sed -n '3p')
  sid=$(printf '%s\n' "$parsed" | sed -n '4p')
fi

if [ "$event" = "beforeSubmitPrompt" ]; then
  reply='{"continue":true}'
elif [ -z "$reply" ]; then
  reply='{}'
fi

if [ -n "$state" ]; then
  sender=""
  if [ -f "$here/led_send.py" ]; then
    sender="$here/led_send.py"
  fi
  if [ -n "$sender" ]; then
    ts=$(perl -MTime::HiRes=time -e 'printf("%.0f", time()*1000)' 2>/dev/null || echo 0)
    python3 "$sender" led "$state" "${sid:-cur-default}" "$ts" >/dev/null 2>&1 || true
  fi
fi

printf '%s\n' "$reply"
exit 0
