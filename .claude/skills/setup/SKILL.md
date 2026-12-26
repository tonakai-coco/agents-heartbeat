---
name: setup
description: >
  Interactive first-time setup for Clawd Heartbeat. Use when the user says
  "set this up", "setup", "install", "get it working", "flash it", asks what to do
  after cloning — or in Japanese:「セットアップして」「初期設定」「導入したい」
  「動かしたい」「書き込んで」. Walks through build & flash → serial port check →
  Claude Code hook install → Cursor hook install → verification, one validated
  step at a time. There is no WiFi step.
---

# Clawd Heartbeat セットアップ手順

各フェーズに検証があります。検証を飛ばして先に進まないこと(失敗箇所の切り分けができなくなる)。
ユーザーの言語(日本語/英語)に合わせて進めてください。
WiFi 設定、secrets.h、固定 IP、`.atom-ip` は使いません。

## 0. 前提確認

1. `pio --version` で PlatformIO Core CLI の有無を確認。なければ `brew install platformio`(macOS)等で導入
2. `python3 --version` で Python 3 があることを確認
3. M5AtomS3 Lite を USB 接続し、`ls /dev/cu.usbmodem*` でポートが見えるか確認
   - 見えない場合: 充電専用ケーブルが最頻出の原因。データ対応ケーブルに交換してもらう
   - AtomS3 Lite はネイティブ USB。Atom Lite 用の CH9102/CP210x ドライバは不要

## 1. ビルドと書き込み

```bash
pio run -t upload
```

- 初回は toolchain のダウンロードで数分かかる(異常ではない)
- `espressif32@6.9.0` の解決に失敗したら**ユーザーに報告**。勝手に最新版へ上げない
- 書き込みモードに入らない場合: リセットボタンを内蔵の緑 LED が点くまで押して離してもらう

**検証**: 書き込み成功後、LED が青(idle)になること。

## 2. シリアルポートの確認

1. `ls /dev/cu.usbmodem*` でポートが見えることを確認する
2. 必要なら `ATOM_PORT` にパスを入れてもらう。パスやシリアル番号はリポジトリへ書かない
3. **検証**: `./led-test.sh status` が `state=` から始まる本文を返すこと

## 3. Claude Code の hook 設定

1. `cp led.sh led_send.py ~/.claude/ && chmod +x ~/.claude/led.sh ~/.claude/led_send.py`
   `led.sh` は同じディレクトリの `led_send.py` を先に探す。2 ファイルを離さない
2. `~/.claude/settings.json` の `hooks` に README 記載の 10 イベントをマージする。
   **既存の settings.json を丸ごと上書きしない**こと。既に hooks キーがある場合は中身を統合。
   編集後は JSON の構文検証を行う
3. すべてのイベントで `"async": true` が付いていることを確認(付いていないと Claude Code がブロックされる)

## 4. Cursor の hook 設定

1. `mkdir -p ~/.cursor && cp cursor-led.sh led_send.py ~/.cursor/ && chmod +x ~/.cursor/cursor-led.sh ~/.cursor/led_send.py`
2. `cursor-hooks.example.json` の内容を `~/.cursor/hooks.json` にマージする。
   **既存の hooks.json を丸ごと上書きしない**こと
3. `cursor-led.sh` の応答は `beforeSubmitPrompt` が `{"continue":true}`、それ以外が `{}`。
   `permission` の allow / deny / ask を返してはならない

## 5. 最終検証

1. Claude Code を再起動してもらい、`/hooks` で全イベントが読み込まれていることを確認
2. 適当なファイルを読ませて: 白の呼吸(作業中)→ 緑点滅 6 秒(完了)→ 青(idle)と遷移すること
3. Claude Code で許可の必要な操作を投げ、赤点滅になること
4. Cursor でもプロンプト送信で白の呼吸、完了で緑になること
5. Cursor の通常のツール承認では赤くならないことを伝える。承認 hook が無い
6. 全部通ったら完了。`docs/LIFECYCLE.md` に「Yes 押したのに赤いまま」等の既知挙動があることを一言案内する

## トラブル時

README のトラブルシュート表と `docs/NOTES.md` を参照。デバイスの状態は
`./led-test.sh status` でセッション別に確認できる。
ボードが無いときの hook 応答は `./test-hooks.sh` で確認できる。
