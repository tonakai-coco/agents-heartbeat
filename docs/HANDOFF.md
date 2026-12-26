# M5AtomS3 Lite で Claude Code と Cursor のステータスを LED 表示する — 引き継ぎ資料

このドキュメントの読み手はコーディングエージェントです。ユーザーの環境で実際に手を動かして構築してもらうことを想定しています。

**先に読むべき前提**: 設計の議論はすでに終わっており、方式は決定済みです。セクション 3 の「採用しなかった案」を読んでから、方式の再検討を提案してください。

---

## 1. 作るもの

Claude Code と Cursor の実行状態を、机の上に置いた M5AtomS3 Lite の LED 1 粒で表示します。ターミナルを見ていなくても「今動いている」「入力待ちで止まっている」「終わった」が視界の端でわかる、というのが目的です。

Claude Code では承認待ちの検知が特に重要です。Cursor には承認 hook が無いので、通常のツール承認では LED は赤くなりません。

## 2. ハードウェア

| 項目 | 内容 |
| :--- | :--- |
| 本体 | M5AtomS3 Lite(ESP32-S3FN8) |
| LED | オンボード WS2812C × 1、**GPIO35** |
| ボタン | **GPIO41**、押下で LOW |
| 給電 | USB Type-C(常時給電前提。電池運用は考えない) |
| USB | ESP32-S3 のネイティブ USB |
| 追加部品 | **なし** |

## 3. アーキテクチャ

### 採用: USB シリアル

ホストの hook が `led_send.py` 経由で 1 行送り、AtomS3 Lite がセッション表を更新します。

```
Claude Code / Cursor hook ──USB serial──> AtomS3 Lite ──> FastLED ──> WS2812C
```

行形式:

- `led <state> <sid> <ts>`
- `rgb <r> <g> <b>`
- `status`

WiFi、WebServer、mDNS、`secrets.h` は実行時に使いません。

### 採用しなかった案とその理由

**Atom Lite でのシリアル直叩き** — Atom Lite は USB-UART 変換チップ経由で、**DTR/RTS が EN/IO0 に接続されているため、ホストがシリアルポートを開くたびに自動リセットが走ります**。hook が発火するたびにボードが再起動し、LED 状態が消えます。この理由で Atom Lite のシリアル方式は不採用のままです。AtomS3 Lite にはその変換チップがありません。この変更で使った個体では、ポートを開いて閉じても uptime は戻りませんでした。

**Atom Lite の WiFi + HTTP** — リセット問題を避けるために採用していた方式です。AtomS3 Lite ではシリアルが使えるので、実行時経路から外しました。USB ケーブルの届く範囲に置く前提です。

**常駐デーモン** — ポートを開きっぱなしにする方式です。hook のたびに開いて閉じる方が、プロセス管理が不要です。

## 4. 状態の定義

| 状態 | 見た目 | 発火元 |
| :--- | :--- | :--- |
| `idle` | 青の常灯(1/2 輝度) | SessionStart / SessionEnd / sessionStart / sessionEnd |
| `tool` | 白の呼吸 | プロンプト送信 / ツール実行 |
| `wait` | 赤の 400ms 点滅、30 秒後に常灯 | Claude Code の PermissionRequest / AskUserQuestion。Cursor の AskQuestion / AskUserQuestion |
| `done` | 緑点滅 6 秒 → idle へ自動復帰 | Stop / stop completed |
| `err` | 赤の高速点滅(120ms) | StopFailure / stop error |

表示の優先度は `wait > err > done > tool > idle`。詳細は `docs/LIFECYCLE.md`。

---

## 5. 作業手順

各フェーズに検証ステップがあります。**検証を飛ばさないでください。**

### フェーズ 0: 環境確認

1. USB ケーブルが**データ通信対応**か確認
2. AtomS3 Lite を接続し、`ls /dev/cu.usbmodem*` でポートが見えるか確認
3. PlatformIO Core CLI と Python 3 があるか確認

**検証**: シリアルポートが `ls` で見えること。

### フェーズ 1: プロジェクト確認

`platformio.ini`:

```ini
[env:m5stack-atoms3]
platform = espressif32@6.9.0
board = m5stack-atoms3
framework = arduino
monitor_speed = 115200
build_flags = -DARDUINO_USB_CDC_ON_BOOT=1
lib_deps = fastled/FastLED@3.7.8
```

**platform をバージョン固定している理由**: 最新を取りに行くと ESP32 Arduino core 3.x 系との噛み合わせでビルドが通らないことがあります。**もし 6.9.0 の解決に失敗する場合はユーザーに報告し、勝手に最新版に上げないでください。**

`M5Atom` / `M5Unified` ライブラリは使いません。FastLED を直接使います。

### フェーズ 2: 書き込み

```bash
pio run -t upload
```

書き込みに失敗する場合は、リセットボタンを内蔵の緑 LED が点くまで押して離します。

**検証**: LED が青になること。

### フェーズ 3: シリアル疎通

```bash
./led-test.sh status
./led-test.sh send wait default 0
./led-test.sh rgb 0 255 0
```

**検証**: status が状態を返し、wait で赤、rgb で緑になること。

### フェーズ 4: hook 設定

Claude Code は `led.sh` と `led_send.py` を `~/.claude/` へ置く。
Cursor は `cursor-led.sh` と `led_send.py` を `~/.cursor/` へ置く。
既存の settings / hooks はマージする。丸ごと上書きしない。

**検証**: Claude Code でファイルを読ませて白 → 緑 → 青。承認が必要な操作で赤。Cursor は承認ダイアログでは赤くならない。

---

## 6. ホスト送信

`led_send.py` が次を行う。

1. `ATOM_PORT` があればそれを使う。無ければ Espressif VID `0x303A` のポートを探す
2. 一時ディレクトリのロックファイルを取る
3. DTR と RTS を false にしてポートを開く
4. 1 行書いて閉じる

デバイスが無いときは約 1 秒で諦める。hook を止めない。

---

## 7. 既知の落とし穴

| 症状 | 原因と対処 |
| :--- | :--- |
| 書き込みモードに入らない | リセットを緑 LED が点くまで押して離す |
| ポートが見えない | 充電専用ケーブル |
| 色が違う | FastLED の `GRB` 指定を確認 |
| Claude Code の hook が発火しない | `/hooks` で読み込みを確認 |
| Cursor の承認待ちで赤くならない | 仕様。承認 hook が無い |
| Cursor のツールが止まる | hook が `permission` を返していないか、JSON 以外を出していないか確認 |
| `loop()` に delay を入れた | 点滅とシリアル読み取りが止まる |

## 8. 作業開始前にユーザーへ確認すること

以下は資料に埋められていません。**推測で埋めずに聞いてください。**

1. **開発環境**: PlatformIO でよいか
2. **hook の適用範囲**: ユーザー全体の設定でよいか、特定プロジェクトのみか
3. **既存の Claude Code settings と Cursor hooks** があるか(マージが必要か)
4. **Claude Code と Cursor のどちらを使うか**

## 9. 参考

- Claude Code hooks リファレンス: https://code.claude.com/docs/en/hooks
- Cursor hooks リファレンス: https://cursor.com/docs/agent/hooks
- FastLED: https://github.com/FastLED/FastLED
- M5AtomS3 Lite: LED = GPIO35、ボタン = GPIO41
