# Clawd Heartbeat

*[English version](README.md)*

M5AtomS3 Lite の LED 1 粒で Claude Code と Cursor の実行状態を表示するステータスインジケータ。
ターミナルを見ていなくても「動いている」「入力待ちで止まっている」「終わった」が視界の端でわかる。

**電子工作は不要。** はんだ付けも配線もなし。M5AtomS3 Lite を書き込み、ガワに入れ、USB でつなぐ。

![4 つの状態](docs/img/thumbnail.jpg)

```
Claude Code / Cursor hooks ──USB serial──> M5AtomS3 Lite ──> FastLED ──> WS2812C
```

設計の経緯・不採用案は [`HANDOFF.md`](docs/HANDOFF.md)、
構築後の運用情報・設計判断ログは [`NOTES.md`](docs/NOTES.md)、
イベントのライフサイクルと LED の対応は [`LIFECYCLE.md`](docs/LIFECYCLE.md) を参照。

## LED 表示

| 状態 | 見た目 | トリガー(hook) |
| :--- | :--- | :--- |
| `idle` | 青(常灯、1/2 輝度) | セッション開始 / 終了 |
| `tool` | 白の呼吸(1.5 秒周期)。オレンジのケース越しでは**ピンクに見える** | プロンプト送信 / ツール実行 |
| `wait` | 赤の 400ms 点滅 × 30 秒 → 赤の常時点灯(10 分で idle へ) | Claude Code の PermissionRequest / AskUserQuestion。Cursor の AskQuestion / AskUserQuestion |
| `done` | 緑の 150ms 点滅 × 6 秒 | ターン完了 |
| `err` | 赤の 120ms 高速点滅 | ターン失敗 |
| レインボー | 10 秒間の虹色スワール、終了後は元の状態表示に戻る | 前面ボタンの押下 |
| 消灯 | 最後のリクエストから 30 分で自動消灯、次のリクエストで復帰 | — |

![待機・作業中・承認待ち・完了のサイクル](docs/img/demo.gif)

*待機 → 作業中 → **承認待ち** → 作業再開 → 完了(`./led-demo.sh clip` で再生したもの)*

ピンクについて: `tool` は LED を白で点灯していますが、オレンジ PLA は緑を強く吸収するため、ハート窓から出てくる光は赤 + 青 = ピンク〜マゼンタになります。フィラメントの色を変えれば見え方も変わります(`led-tuning` スキルで色の再選定ができます)。

**複数セッション対応**: セッション別(最大 8)に状態を保持し、`wait > err > done > tool > idle`
の優先度で集約表示する。どれかのセッションが待ちなら他が何をしていても赤点滅。
10 分更新のないセッションは自動失効。Cursor のセッション ID には `cur-` を付け、Claude Code の ID と衝突しないようにする。

**Cursor の待ち表示の穴**: Cursor には PermissionRequest 相当の hook がない。通常のツール承認ダイアログでは LED は赤くならない。赤くなるのは AskQuestion / AskUserQuestion のときだけ。

## ハードウェア

- M5AtomS3 Lite(ESP32-S3FN8)、オンボード WS2812C × 1(GPIO35)
- 前面ボタンは GPIO41、押下で LOW
- USB Type-C のネイティブ USB、常時給電
- 追加部品なし

以前 Atom Lite でシリアル直結を不採用にした理由は、USB-UART 変換の DTR/RTS がポートを開くたびにボードをリセットしたため。AtomS3 Lite はその変換チップが無い。この変更で使った個体では、シリアルポートを開いて閉じたあともファームの uptime が継続した。

## セットアップ

### 楽な方法: Claude Code にやらせる

このリポジトリには `CLAUDE.md` とスキル 2 つが同梱されています。clone して中で Claude Code を開き、こう言うだけ:

> **「セットアップして」** — 書き込み → シリアルポート確認 → Claude Code と Cursor の hook 設定を、各ステップ検証しながら進めます
>
> **「緑がケース越しだと暗い」**(色・明るさの不満なんでも)— `led-tuning` スキルが、あなたのフィラメントでの実測 → 調整 → 書き込みのループを回します

手動でやりたい場合は以下が同じ手順です。

### 1. ビルドと書き込み

要件: [PlatformIO Core CLI](https://platformio.org/)(`brew install platformio`)と Python 3

```bash
pio run -t upload
```

書き込みモードに入らないときは、リセットボタンを内蔵の緑 LED が点くまで押し、離す。

`platform = espressif32@6.9.0` は意図的なバージョン固定。勝手に上げないこと(docs/NOTES.md 参照)。

書き込み後にシリアルポートを確認する:

```bash
ls /dev/cu.usbmodem*
```

ホスト側ヘルパは Espressif USB(VID `0x303A`)の `/dev/cu.usbmodem*` を探す。パスを固定したいときは環境変数 `ATOM_PORT` を使う。デバイスパスやシリアル番号はコミットしない。

### 2. Claude Code の hook 設定

[`led.sh`](led.sh) と [`led_send.py`](led_send.py) を同じディレクトリへ置く:

```bash
cp led.sh led_send.py ~/.claude/ && chmod +x ~/.claude/led.sh ~/.claude/led_send.py
```

`led.sh` はまず自分と同じ場所の `led_send.py` を探す。この 2 ファイルは必ず並べて置く。

led.sh は単なる送信ラッパーではなく、以下を担っている(詳細は docs/NOTES.md):

- stdin の hook JSON から `session_id` を抽出してセッション別に送信
- AskUserQuestion(選択肢ダイアログ)の表示を wait に変換
- ダイアログ応答待ち中はマーカーファイルを置き、サブエージェント等の tool イベントによる赤の上書きを防ぐ
- ダイアログ表示中はトランスクリプトを監視し、hook に流れない「拒否」「Ctrl+C 中断」を検知して赤を解除する
- 送信時刻(ms)を付与し、async hook の着弾順逆転をデバイス側で排除

`~/.claude/settings.json` の `hooks` に以下をマージする(全イベント `"async": true` 必須)。ファイル全体は上書きしない:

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

Claude Code を再起動し、`/hooks` で読み込みを確認。

### 3. Cursor の hook 設定

[`cursor-led.sh`](cursor-led.sh) と [`led_send.py`](led_send.py) を同じディレクトリへ置く:

```bash
mkdir -p ~/.cursor
cp cursor-led.sh led_send.py ~/.cursor/ && chmod +x ~/.cursor/cursor-led.sh ~/.cursor/led_send.py
```

[`cursor-hooks.example.json`](cursor-hooks.example.json) の内容を `~/.cursor/hooks.json` にマージする。ファイル全体は上書きしない。`cursor-led.sh` は JSON だけを出し、`permission` の allow / deny / ask は返さない。

## FAQ — 既知の挙動

Claude Code の hook はダイアログへの「回答」や「中断」を通知しない。詳しい仕組みは [LIFECYCLE.md](docs/LIFECYCLE.md) 参照。

**Q. 承認(Yes)したのに赤のまま**
承認の瞬間に発火するイベントが存在しない。次の信号は承認したコマンドの完了なので、赤の長さ = そのコマンドの実行時間。

**Q. No で拒否 / Ctrl+C で中断したのに赤のまま**
拒否・中断はどの hook イベントも発火しない。led.sh はダイアログ表示中だけトランスクリプトを監視し、痕跡を検知して数秒で赤を解除する。

**Q. Cursor でツール承認を求められたのに白のまま**
Cursor には承認 hook がない。Cursor で赤くなるのは AskQuestion / AskUserQuestion のときだけ。

**Q. 終わったはずなのに白の呼吸が続く**
別のセッションが作業中だとそちらが表示される。`./led-test.sh status` でどのセッションが状態を握っているか確認できる。手動テスト送信の残留は 2 分で自動失効する。

**Q. 何も点いていない**
最後のイベントから 30 分で自動消灯する。次のイベントで復帰する。

## シリアルプロトコル

1 コマンド 1 行、改行終端:

| 行 | 説明 |
| :--- | :--- |
| `led <state> <sid> <ts>` | 状態送信。`state` は idle/tool/wait/done/err。`sid` は最大 47 文字。`ts` はミリ秒。`0` なら常に適用。古い `ts` は `stale` として棄却 |
| `rgb <r> <g> <b>` | 任意色を直接点灯(次の `led` か 10 分で通常動作に復帰) |
| `status` | 集約状態・セッション数・uptime・セッション別内訳 |

ホスト側スクリプトは `led_send.py` を呼ぶ。ヘルパはポートを探し、ロックファイルを取り、DTR と RTS を false にして開き、1 行書いて閉じる。常駐デーモンは置かない。

## 発光テスト

```bash
./led-test.sh coupon        # ケース素材の透過テスト(対話式。通常のターミナルで実行)
./led-test.sh states        # 5 状態を順に再生
./led-test.sh rgb 0 255 0   # 任意色を点灯
./led-test.sh ramp 0 255 0  # 指定色を 8 段階で暗→明
./led-test.sh status        # デバイスの状態確認
./led-test.sh off           # idle に戻す
./test-hooks.sh             # ボード不要の hook 検査
```

撮影や動作確認には `led-demo.sh` を使う:

```bash
./led-demo.sh                  # 5 状態を順に再生
./led-demo.sh clip             # 動画/GIF 用の 16 秒シーケンス
./led-demo.sh story            # 実運用の流れ: 作業中 → 承認待ち → 承認後 → 完了
./led-demo.sh wait-full        # wait の点滅 → 30 秒で常灯に切り替わるところまで
./led-demo.sh states --solo    # 他セッションを黙らせて確実に再生
./led-demo.sh states --loop --lead 10
```

## トラブルシュート

| 症状 | 対処 |
| :--- | :--- |
| 書き込みモードに入らない | リセットを緑 LED が点くまで押して離す |
| `led-test.sh status` がデバイスを見つけない | AtomS3 Lite を挿し、`ls /dev/cu.usbmodem*` を確認。必要なら `ATOM_PORT` で指定 |
| Claude Code の承認待ちなのに赤くならない | `/hooks` で PermissionRequest の読み込みを確認 |
| Cursor の承認待ちなのに赤くならない | 仕様。Cursor には承認 hook がない |
| Claude Code が重い | hooks の `async: true` を確認。シリアルヘルパは約 1 秒で諦める |
| Cursor の hook 導入後にツールが止まる | `cursor-led.sh` が `{}` か `{"continue":true}` だけを出し、`permission` を返していないか確認 |
| `pio device monitor` が動かない | TTY 必須。シリアルを読むときは DTR と RTS を false にする |

## ケース

Clawd 風のピクセルアートなフィギュアで、胸のハート窓はデッドフロント構造(本体と一体で印刷した 0.4mm のオレンジ PLA 薄皮 + LED からの空気層 8〜10mm)。STL: [MakerWorld](https://makerworld.com/ja/models/3159586-clawd-heartbeat)。

## ライセンスと免責

コードは [MIT ライセンス](LICENSE)です。本プロジェクトは**非公式のファンプロジェクト**であり、Anthropic とは無関係です。"Claude"、"Claude Code"、Clawd のキャラクターは Anthropic に帰属します。
