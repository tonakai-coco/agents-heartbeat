# NOTES — 運用情報と設計判断ログ

このファイルは引き継ぎ用。使い方・セットアップは [README.md](../README.md)、
初期構築前の設計経緯は [HANDOFF.md](HANDOFF.md) を参照。

## 稼働情報(この個体)

個体固有の値(シリアルポート・シリアル番号)は `LOCAL.md`(gitignore 済み)に記載。

- 通信: USB シリアル。ホストは `led_send.py` が Espressif VID `0x303A` の `/dev/cu.usbmodem*` を探す
- ポート固定: 環境変数 `ATOM_PORT`。デバイスパスはコミットしない
- WiFi・固定 IP・`.atom-ip` は使わない

## 設計判断ログ

### AtomS3 Lite の USB シリアルへ移行(2026-12-26)

Atom Lite では USB-UART 変換の DTR/RTS が、ホストがポートを開くたびに EN/IO0 を叩いて再起動した。
そのためシリアル直結は不採用にし、WiFi + HTTP を使っていた。
AtomS3 Lite は ESP32-S3 のネイティブ USB で、Atom Lite のリセット回路は無い。この変更で使った個体では、既定オープン、DTR/RTS false、DTR/RTS true のいずれでも、開閉後の uptime は戻らなかった。
実行時経路から WiFi、WebServer、mDNS、`secrets.h` を外し、ファームはシリアル行だけを読む。

行形式は次の 3 つ。改行終端。

- `led <state> <sid> <ts>`
- `rgb <r> <g> <b>`
- `status`

セッション表はファームが持つ。ホストはイベントを状態に写して 1 行書くだけ。
送信は `led_send.py` に集約する。ポート探索、ロックファイル、DTR/RTS false、1 行書き込み、クローズ。
常駐デーモンは置かない。macOS には `flock` コマンドが無いので、ロックは一時ディレクトリの排他ファイルで取る。
pyserial は使わず、Python 3 標準ライブラリだけで開く。

### Cursor 対応と待ち表示の穴(2026-12-26)

Cursor hook は `cursor-led.sh` が受ける。セッション ID は `conversation_id`、無ければ `session_id`。
先頭に `cur-` を付けて 47 文字に切る。
`beforeShellExecution` と `beforeMCPExecution` は待ちにしない。ユーザーへの質問を意味しない。
Cursor には PermissionRequest が無い。通常のツール承認ダイアログでは LED を赤くしない。
赤くするのは `preToolUse` の `AskQuestion` / `AskUserQuestion` だけ。
`cursor-led.sh` は必ず exit 0 し、stdout には JSON だけを出す。
`beforeSubmitPrompt` は `{"continue":true}`、それ以外は `{}`。
`permission` の allow / deny / ask は返さない。不正な応答はエージェントを止め得る。

### 承認待ち検知は `Notification` ではなく `PermissionRequest`(2026-08-06)

引き継ぎ資料の指定は `Notification`(matcher: `permission_prompt`)だったが、
実測で「ユーザーがしばらく操作していないときしか発火しない」ことが判明。
`Notification` は通知送信後に発火する副作用イベントで即時性がない。
`PermissionRequest`(matcher: `*`)は agentic loop の同期フロー
(PreToolUse → PermissionRequest → ツール実行)に組み込まれており、
権限確認の瞬間に確実に発火する。

### `PostToolUse` → tool を追加(2026-08-06)

引き継ぎ資料は PostToolUse を意図的に不使用としていたが、それは「ツール完了後も
tool 表示のままが正しいから不要」という理由。承認後に長時間コマンドが走ると
wait の赤が張り付く問題への復帰用途は想定外だったため、追加しても設計意図と矛盾しない。

### LED 表示のチューニング経緯(2026-08-06〜08)

- tool: 黄 250ms 点滅 → 目に痛い → オレンジ 750ms 点滅 → ふわっとさせたい →
  オレンジの呼吸 → オレンジケース越しだと wait の赤と区別不能 → 白の呼吸 →
  紫を試す → 「ラブホみたい」で NG → **白の呼吸で最終確定**
- オレンジを LED で出すときは緑成分をかなり絞る必要がある(CRGB(255,96,0) でも黄色に見える。40 で OK)
- wait: 赤の呼吸 → 目立たせるため **400ms 点滅**に(err の 120ms と速度で区別)
  → さらに二段階化(2026-08-09): **点滅は最初の 30 秒(WAIT_BLINK_MS)だけ、以降は赤の常時点灯**。
  点滅しっぱなしはうるさい一方、常灯が残ることで離席から戻ったときに承認待ちに気づける。
  切替の基準はセッションの wait 開始時刻(waitSince)なので複数セッションでも正しく動く
- done: 緑常灯 3 秒 → 6 秒 → **150ms 点滅 × 6 秒**
- tool / wait はピーク輝度 170 に減光(255 は明るすぎ)。done / err はフル輝度のまま
- idle: 明度 12 の「ごく暗い青」 → ケース越しの視認用に **170(フルの 2/3)** に増光(2026-08-08)
- 白と青の役割を一度反転 → 再反転して元に戻した(2026-08-09)。最終形: **tool = 白の呼吸(ピーク 255)、idle = 青の常灯(128 = 1/2)**
- **オレンジケース越しでは白がピンク〜マゼンタに見える**(2026-08-11、完成品の写真で確認)。
  オレンジの顔料が緑を最も強く吸収するため、白(R+G+B)から緑が抜けて R+B = ピンクになる。
  意図した色ではないが「光るハート」としては可愛いのでそのまま採用し、ドキュメントに補足を入れた。
  同様に idle の青も紫寄りに見える。フィラメントを変えると見え方が変わるので、
  配布先には led-tuning スキルで再調整してもらう前提
- BRIGHTNESS はケース(拡散シェード)前提で 255。裸運用なら 30〜50 に戻す

### 複数セッション対応(2026-08-08)

複数セッションが並行すると状態を上書きし合うため、
ファームウェアでセッション別(最大 8、10 分無更新で失効)に状態を保持し、
`wait > err > done > tool > idle` の優先度で集約表示。
done はセッション単位で 6 秒後に失効するので、他セッション作業中でも完了フラッシュは見える。
`led.sh` が hook の stdin JSON から `session_id` を抽出して送る。
手動実行(tty)時は `sid=default` になり、実セッションの表示を専有しない。

### 中断・拒否時の赤張り付き: hook では検知不可能と結論(2026-08-09)

権限ダイアログを No で拒否 / Ctrl+C で中断しても、**どの hook イベントも発火しない**
(v2.1.226 で実測確定)。全 15 イベント(PermissionDenied / PostToolUseFailure /
PostToolBatch / MessageDisplay / Stop / Notification 等)にロガーを仕込んでテストし、
ダイアログ表示の PermissionRequest 以降は完全に無音だった。
`PermissionDenied` はドキュメントどおり「auto mode classifier による拒否」専用で、
手動拒否では発火しない(設定には残してあるが実質未使用)。
`Stop` は正常完了時のみで、中断時は発火しない。

**現状の挙動(仕様として受容)**: 拒否・中断後の赤は
(1) 次のプロンプト入力(UserPromptSubmit → tool)で即解除、
(2) 何もしなければ 10 分のセッション失効(STALE_MS)で idle に落ちる。
wait 専用の短い失効は「離席中の本物の承認待ちが消えてしまう」ため意図的に入れていない。

**再調査するときのデバッグ手法**: stdin の JSON をログに落とすだけのスクリプト
(`date; cat >> ~/.claude/led-events.log`)を全イベントに `async: true` で仕込むと、
何がいつ発火するか確実に観測できる。

### 選択肢ダイアログ(AskUserQuestion)も wait 扱い(2026-08-09)

AskUserQuestion に専用イベントはないが、ツール呼び出しなので PreToolUse が発火する。
`led.sh` 側で「PreToolUse かつ tool_name = AskUserQuestion」なら tool の代わりに wait を送る。
回答すると PostToolUse → tool で自動解除。settings.json の変更は不要(matcher で分けると
`*` と二重マッチして tool/wait が競合するため、led.sh 内で判定するのが正解)。
led.sh は毎回実行されるので変更は再起動不要で即反映される。

### 着弾順逆転の排除: 送信タイムスタンプ(2026-08-09)

権限ダイアログでは PreToolUse(tool)と PermissionRequest(wait)が async でほぼ同時に走り、
着弾順が逆転して「ダイアログ表示中なのに白」になることがある。
対策: ホストが送信時刻(ms)を付け、
ファームウェアはセッションごとに最後に適用した ts を記憶して**古い ts の更新を棄却**(`stale` 応答)。
ts=0 は常に適用。検証は `./led-test.sh send <state> <sid> <ts>` で
wait(ts大)→ tool(ts小)を送り、state=wait が維持されることを確認。

### サブエージェント・連続 Permission による白上書きの根治(2026-08-09)

実測でわかった事実:
- **サブエージェントのツールイベントは親と同じ session_id で発火する**。メインが
  ダイアログ待ちでも、裏のサブエージェントが tool を送り続けて赤を上書きしていた
- **PermissionRequest の hook JSON には tool_use_id が無い**
- **割り込みメッセージ(Ctrl+C 後の入力)では UserPromptSubmit が発火しない**ことがある

対策(led.sh 内、実物は repo の `led.sh` を参照):
- PreToolUse ごとに「直近の呼び出し(tool_use_id + tool 名)」を pending ファイルに記録
- ダイアログ表示(PermissionRequest / AskUserQuestion)で marker ファイルを作成。
  PermissionRequest は pending から tool_use_id を補完(tool 名一致を確認)
- marker 存在中の tool イベントは wait に変換(赤を維持)。解除は
  (1) marker と同じ tool_use_id の PostToolUse / PostToolUseFailure、
  (2) UserPromptSubmit、(3) done / err / idle、(4) marker の TTL 10 分
- settings.json に PostToolUseFailure → tool を追加(失敗完了でも解除できるように)

### 手動送信(sid=default)の失効を 2 分に短縮(2026-08-09)

led.sh / led-test.sh をターミナルから手で叩くと `default` セッションとして記録されるが、
10 分間 tool 等に残留して「ターン完了後も白い呼吸が続く」事故が起きた。
default だけ失効を DEFAULT_STALE_MS(2 分)に短縮。テスト後は `./led-test.sh off` で
明示的に idle に戻すのが行儀としては正しい。

### 拒否・中断をトランスクリプト監視で検知(2026-08-14)

「No / Ctrl+C はどの hook でも検知不可能」の結論は hook の世界では今も正しいが、
トランスクリプト(JSONL)を tail して状態推測する手法を、盲点の補完に採用した。

- 拒否 → `"content": "The user doesn't want to proceed with this tool use..."` の
  tool_result、中断 → `"text": "[Request interrupted by user]"` が**即座に**記録される
- led.sh がダイアログのマーカー作成時に短命の監視プロセスを spawn し、
  hook JSON の transcript_path の追記分を 1 秒間隔で監視。検知したら marker 削除 + idle 送信
- **構造的マッチ**が重要: 会話文中で同じ文字列を引用すると JSON 内では `\"` に
  エスケープされるため、フィールド構造ごとマッチすれば誤発火しない
- 監視はマーカー消失か 10 分で自然終了。常駐デーモンなし
- 文字列は Claude Code のバージョンで変わり得るベストエフォート。取りこぼしても
  従来の保険(次プロンプト / 10 分 TTL)がそのまま効く

permission prompt はトランスクリプトに記録されないため、
承認待ちの検知は hooks(PermissionRequest)の方が確実。hooks 主 + 監視補完。

### 自動消灯(2026-08-06)

最後のシリアルコマンドから 30 分(`OFF_MS`)で完全消灯、次のコマンドで復帰。
`STALE_MS`(セッション失効)とは別のタイマー(`lastRequest`)。

## ケース設計(3D プリント、Clawd 風キャラ)

- 胸のハート窓のデッドフロント構造: オレンジ PLA 薄皮 **0.4mm** を本体と一体印刷
  + LED からの空気層 **8〜10mm**
- 目は別ジョブで印刷して接着。ケーブルは四方の切り欠きでどの方向にも出せる
- お腹と背中の 2 パーツ構成で、**6mm×3mm 円形磁石 × 4 個**で留める
- 遮光したい壁は 1.5mm 以上
- 白 PLA は最も光を通す色
- オレンジ PLA は色フィルタとして働く(緑・青を減衰)。tool を白にしたのはこのため
- ハート上部の谷は幅 1.5mm 以上ないと潰れる
- ボタン穴なし(書き込み時はケースから外す運用)

## 開発の落とし穴

- `pio device monitor` は TTY 必須でバックグラウンド実行不可。シリアルを読むときは
  DTR と RTS を false にする
- `platform = espressif32@6.9.0` 固定は Espressif が PlatformIO 公式プラットフォームの
  保守を終了しているため。最新にすると Arduino core 3.x との噛み合わせでビルドが通らないことがある
- FastLED も `3.7.8` に固定している。`^3.6.0` 指定だと最新版が入り、この platform
  ではビルドは通るが LED が更新されなくなる。上げる場合は `led-test.sh rgb` で色が変わることを目視確認する
- `loop()` に `delay()` を入れない。点滅は全て `millis()` 差分で描画し、シリアル読み取りもノンブロッキング
- AtomS3 Lite の LED は GPIO35、ボタンは GPIO41。押下で LOW。`INPUT_PULLUP` を使う
- `board = m5stack-atoms3` は `ARDUINO_USB_MODE=1` を既に持つ。`Serial` を USB CDC にするため
  `-DARDUINO_USB_CDC_ON_BOOT=1` を足す
