#include <FastLED.h>
#include <string.h>
#include <stdlib.h>

const uint8_t BRIGHTNESS = 255;     // ケース(拡散シェード)前提で最大。裸運用なら 30〜50 に戻す

#define LED_PIN 35                        // AtomS3 Lite の WS2812C
#define BTN_PIN 41                        // 本体前面ボタン(押下で LOW、基板 10k プルアップ)
#define RAINBOW_MS 10000UL                // ボタン押下でレインボー表示する時間
#define STALE_MS (10UL * 60UL * 1000UL)   // 10分更新がないセッションは失効
#define DEFAULT_STALE_MS (2UL * 60UL * 1000UL) // 手動送信(sid=default)は 2分で失効(テストの残留対策)
#define OFF_MS   (30UL * 60UL * 1000UL)   // 30分リクエストがなければ消灯
#define DONE_MS  6000UL                   // done の表示時間
#define WAIT_BLINK_MS 30000UL             // wait の点滅時間(以降は常時点灯で 10 分待って idle へ)
#define MAX_SESSIONS 8
#define SERIAL_LINE_MAX 96

CRGB leds[1];

enum State { IDLE, TOOL, WAIT, DONE, ERR };

// 複数セッションが同時に届いても上書きし合わないよう、
// セッション別に状態を持ち、表示は優先度(wait > err > done > tool > idle)で集約する
struct Session {
  char id[48];
  State st;
  unsigned long since;   // この状態になった時刻(done の失効判定用)
  unsigned long seen;    // 最終更新時刻(セッション失効判定用)
  uint64_t lastTs;       // 最後に適用した送信タイムスタンプ(順序逆転の排除用)
  bool used;
};
Session sessions[MAX_SESSIONS];

State shown = IDLE;               // 現在表示中の集約状態
unsigned long shownSince = 0;     // 点滅の位相基準
unsigned long waitSince = 0;      // 最新の wait 開始時刻(点滅→常灯の切替基準)
unsigned long lastRequest = 0;

bool rawActive = false;           // 発光テスト(rgb)の直接制御中
CRGB rawColor = CRGB::Black;
unsigned long rawSince = 0;

bool rainbowActive = false;       // ボタン押下によるレインボー表示中
unsigned long rainbowSince = 0;   // レインボー開始時刻

char lineBuf[SERIAL_LINE_MAX];
uint8_t lineLen = 0;
bool lineOverflow = false;

Session* findSlot(const char* sid) {
  for (auto& s : sessions) if (s.used && strcmp(s.id, sid) == 0) return &s;
  for (auto& s : sessions) if (!s.used) return &s;
  Session* oldest = &sessions[0];
  for (auto& s : sessions) if (s.seen < oldest->seen) oldest = &s;
  return oldest;
}

void reply(const char* msg) {
  // USB CDC の送信待ちで loop を止めない。ホストは led/rgb の応答を読まなくてよい
  size_t n = strlen(msg);
  if (Serial.availableForWrite() >= (int)n) Serial.print(msg);
}

bool parseState(const char* s, State* out) {
  if      (strcmp(s, "tool") == 0) *out = TOOL;
  else if (strcmp(s, "wait") == 0) *out = WAIT;
  else if (strcmp(s, "done") == 0) *out = DONE;
  else if (strcmp(s, "err")  == 0) *out = ERR;
  else if (strcmp(s, "idle") == 0) *out = IDLE;
  else return false;
  return true;
}

void applyLed(const char* stateName, const char* sidIn, const char* tsIn) {
  State st;
  if (!parseState(stateName, &st)) {
    reply("err unknown state\n");
    return;
  }

  char sid[48];
  if (!sidIn || sidIn[0] == 0) {
    strcpy(sid, "default");
  } else {
    strncpy(sid, sidIn, sizeof(sid) - 1);
    sid[sizeof(sid) - 1] = 0;
  }

  unsigned long now = millis();
  Session* slot = findSlot(sid);
  if (!slot->used || strcmp(sid, slot->id) != 0) {
    strncpy(slot->id, sid, sizeof(slot->id) - 1);
    slot->id[sizeof(slot->id) - 1] = 0;
    slot->used = true;
    slot->st = IDLE;
    slot->since = now;
    slot->lastTs = 0;
  }

  // async hook の着弾順が逆転することがあるため、
  // 送信タイムスタンプ(ts)が前回適用分より古い更新は捨てる(ts=0 は常に適用)
  uint64_t ts = tsIn ? strtoull(tsIn, nullptr, 10) : 0;
  if (ts > 0 && ts < slot->lastTs) {
    slot->seen = now;   // セッションは生きているので失効タイマーだけ更新
    reply("stale\n");
    return;
  }
  if (ts > 0) slot->lastTs = ts;

  if (slot->st != st) slot->since = now;
  slot->st = st;
  slot->seen = now;

  rawActive = false;
  lastRequest = now;
  reply("ok\n");
}

void applyRgb(const char* r, const char* g, const char* b) {
  auto clampByte = [](const char* v) -> uint8_t {
    int n = v ? atoi(v) : 0;
    if (n < 0) n = 0;
    if (n > 255) n = 255;
    return (uint8_t)n;
  };
  rawColor = CRGB(clampByte(r), clampByte(g), clampByte(b));
  rawActive = true;
  rawSince = millis();
  lastRequest = rawSince;
  reply("ok\n");
}

unsigned long staleFor(const Session& s) {
  return (strcmp(s.id, "default") == 0) ? DEFAULT_STALE_MS : STALE_MS;
}

State aggregate(unsigned long now) {
  bool anyWait = false, anyErr = false, anyDone = false, anyTool = false;
  for (auto& s : sessions) {
    if (!s.used || now - s.seen > staleFor(s)) continue;
    State st = s.st;
    if (st == DONE && now - s.since > DONE_MS) st = IDLE;
    if (st == WAIT && s.since > waitSince) waitSince = s.since;
    if      (st == WAIT) anyWait = true;
    else if (st == ERR)  anyErr  = true;
    else if (st == DONE) anyDone = true;
    else if (st == TOOL) anyTool = true;
  }
  if (anyWait) return WAIT;
  if (anyErr)  return ERR;
  if (anyDone) return DONE;
  if (anyTool) return TOOL;
  return IDLE;
}

int activeSessions(unsigned long now) {
  int n = 0;
  for (auto& s : sessions) if (s.used && now - s.seen <= staleFor(s)) n++;
  return n;
}

void printStatus() {
  const char* names[] = {"idle", "tool", "wait", "done", "err"};
  unsigned long now = millis();
  Serial.print("state=");
  Serial.println(rawActive ? "raw" : names[(int)aggregate(now)]);
  Serial.print("sessions=");
  Serial.println(activeSessions(now));
  Serial.print("uptime=");
  Serial.print(now / 1000);
  Serial.println("s");
  for (auto& s : sessions) {
    if (!s.used || now - s.seen > staleFor(s)) continue;
    Serial.print("  ");
    Serial.print(s.id);
    Serial.print(" ");
    Serial.print(names[(int)s.st]);
    Serial.print(" age=");
    Serial.print((now - s.seen) / 1000);
    Serial.println("s");
  }
}

void handleLine(char* line) {
  if (line[0] == 0) return;
  if (strcmp(line, "status") == 0) {
    printStatus();
    return;
  }

  char* save = nullptr;
  char* cmd = strtok_r(line, " ", &save);
  if (!cmd) return;

  if (strcmp(cmd, "led") == 0) {
    char* state = strtok_r(nullptr, " ", &save);
    char* sid = strtok_r(nullptr, " ", &save);
    char* ts = strtok_r(nullptr, " ", &save);
    if (!state) {
      reply("err usage\n");
      return;
    }
    applyLed(state, sid, ts);
    return;
  }

  if (strcmp(cmd, "rgb") == 0) {
    char* r = strtok_r(nullptr, " ", &save);
    char* g = strtok_r(nullptr, " ", &save);
    char* b = strtok_r(nullptr, " ", &save);
    if (!r || !g || !b) {
      reply("err usage\n");
      return;
    }
    applyRgb(r, g, b);
    return;
  }

  reply("err unknown\n");
}

void pollSerial() {
  while (Serial.available() > 0) {
    int c = Serial.read();
    if (c < 0) break;
    if (c == '\r') continue;
    if (c == '\n') {
      if (!lineOverflow) {
        lineBuf[lineLen] = 0;
        handleLine(lineBuf);
      } else {
        reply("err overflow\n");
      }
      lineLen = 0;
      lineOverflow = false;
      continue;
    }
    if (lineLen + 1 < SERIAL_LINE_MAX) {
      lineBuf[lineLen++] = (char)c;
    } else {
      lineOverflow = true;
    }
  }
}

void render() {
  unsigned long now = millis();

  // ボタン押下によるレインボー(10 秒): 何よりも優先して表示
  // 減算で判定(millis() オーバーフロー対策。絶対値比較だと 49.7 日周回後に誤発動する)
  if (rainbowActive) {
    if (now - rainbowSince < RAINBOW_MS) {
      leds[0] = CHSV((uint8_t)(now / 8), 255, 255);   // 約 2 秒で色相一周
      FastLED.show();
      return;
    }
    rainbowActive = false;
  }

  // 30分リクエストがなければ消灯(次のリクエストで復帰)
  if (now - lastRequest > OFF_MS) {
    leds[0] = CRGB::Black;
    FastLED.show();
    return;
  }

  if (rawActive) {
    if (now - rawSince > STALE_MS) rawActive = false;
    leds[0] = rawColor;
    FastLED.show();
    return;
  }

  State agg = aggregate(now);
  if (agg != shown) {
    shown = agg;
    shownSince = now;
  }
  unsigned long t = now - shownSince;
  CRGB c = CRGB::Black;

  switch (shown) {
    case IDLE:
      c = CHSV(160, 255, 128);                         // 青(フルの 1/2。ケース越し視認用)
      break;
    case TOOL:
      c = CRGB::White;                                 // 白の呼吸(オレンジケース越しでも赤と混同しない)
      c.nscale8(beatsin8(40, 10, 255));
      break;
    case WAIT:
      // 最初の 30 秒は点滅で気づかせ、以降は常灯(離席から戻ったとき用)
      if (now - waitSince < WAIT_BLINK_MS)
        c = ((t / 400) % 2) ? CRGB(170, 0, 0) : CRGB::Black;   // err(120ms)より遅い点滅で区別
      else
        c = CRGB(170, 0, 0);
      break;
    case DONE:
      c = ((t / 150) % 2) ? CRGB::Green : CRGB::Black;
      break;
    case ERR:
      c = ((t / 120) % 2) ? CRGB::Red : CRGB::Black;
      break;
  }
  leds[0] = c;
  FastLED.show();
}

void setup() {
  Serial.begin(115200);
  Serial.setTxTimeoutMs(0);
  pinMode(BTN_PIN, INPUT_PULLUP);   // GPIO41、基板 10k プルアップ、押下で LOW
  FastLED.addLeds<WS2812B, LED_PIN, GRB>(leds, 1);
  FastLED.setBrightness(BRIGHTNESS);
  lastRequest = millis();
  shownSince = millis();
  leds[0] = CHSV(160, 255, 128);
  FastLED.show();
}

void loop() {
  pollSerial();

  // 前面ボタン: 押下(立ち下がり)でレインボー 10 秒。消灯中でも起きる
  static bool btnPrev = true;
  static unsigned long btnLast = 0;
  bool btn = digitalRead(BTN_PIN);
  if (btnPrev && !btn && millis() - btnLast > 250) {   // 250ms デバウンス
    btnLast = millis();
    rainbowSince = millis();
    rainbowActive = true;
    lastRequest = millis();   // 自動消灯タイマーもリセット(押せば必ず光る)
  }
  btnPrev = btn;

  render();
}
