import ael
import ael.impl
import ael.ref

# === 意図 ==============================================================

ael.Requirement("glanceable_status") {
    title = "一目で分かるエージェント状態"
    statement = "机上の LED は、エージェントが作業中か、待機中か、完了か、失敗かを示す。"
    description = "端末から離れていても、ツール実行、ユーザー待ちのダイアログ、ターン完了、ターン失敗が見える。"
}

ael.Requirement("hook_fail_open") {
    title = "フックは失敗しても続行する"
    statement = "AtomS3 Lite が外れていても混雑していても、エージェントのフックはすぐに終わる。"
    description = "ポートが無い、ロックがタイムアウトする、シリアルが失敗しても、Claude Code や Cursor を止めてはならない。"
}

ael.Requirement("session_isolation") {
    title = "同時セッションの分離"
    statement = "同時に動くエージェントセッションは LED 状態を別々に保ち、互いの状態を上書きしない。"
    description = "Claude Code と Cursor は同時に実行できる。ファームウェアは優先度でそれらの状態を集約する。"
}

ael.Constraint("atoms3_usb_serial") {
    category = "platform"
    scope = [ref.component("firmware"), ref.component("host_transport")]
    title = "AtomS3 の USB シリアル"
    statement = "実行時の制御は AtomS3 Lite のネイティブ USB シリアルポートと、改行で終わる一行を使う。"
    description = "WiFi、HTTP サーバ、固定のデバイスパスは実行時の経路に含めない。ATOM_PORT で探索結果を上書きできる。"
}

ael.Constraint("hook_time_budget") {
    category = "resource"
    scope = [
        ref.component("host_transport"),
        ref.component("claude_hooks"),
        ref.component("cursor_hooks"),
    ]
    title = "フックの時間予算"
    statement = "ボードやポートが使えないとき、ホストの送信経路は1秒以内に諦める。"
}

ael.Constraint("pinned_firmware_build") {
    category = "compatibility"
    scope = [ref.component("firmware")]
    title = "固定したファームウェアのツールチェーン"
    statement = "LED の目視確認で更新を確かめない限り、ファームウェアのビルドは espressif32 6.9.0 と FastLED 3.7.8 に留める。"
}

ael.Constraint("no_blocking_loop") {
    category = "platform"
    scope = [ref.component("firmware")]
    title = "ブロックしないファームウェアループ"
    statement = "ファームウェアのループは delay を使わず、millis の差分でシリアル入力と LED アニメーションを処理する。"
}

ael.Invariant("wait_priority") {
    category = "safety"
    scope = [ref.component("firmware"), ref.component("firmware").state("session_table")]
    title = "待機が他の状態より優先する"
    statement = "生きている wait セッションが一つでもあれば、他のセッションに関係なく集約 LED は wait のままになる。"
}

ael.Invariant("stale_timestamp_dropped") {
    category = "consistency"
    scope = [ref.component("firmware"), ref.component("firmware").operation("apply_led")]
    title = "古いタイムスタンプは捨てる"
    statement = "より古い正のタイムスタンプを持つセッション更新は、最後に適用した状態を置き換えない。"
}

ael.Invariant("cursor_permission_neutral") {
    category = "security"
    scope = [ref.component("cursor_hooks"), ref.component("cursor_hooks").operation("map_event")]
    title = "Cursor の応答は権限に関与しない"
    statement = "Cursor フックの stdout は JSON オブジェクト一つであり、権限の許可、拒否、確認要求をしない。"
}

ael.Invariant("cursor_session_prefix") {
    category = "consistency"
    scope = [ref.component("cursor_hooks")]
    title = "Cursor のセッション ID は区別したままにする"
    statement = "Cursor のセッション ID は cur- 接頭辞を保ち、47文字以内に収める。"
}

# === 構成 ==============================================================

ael.Interface("serial_commands") {
    mechanism = "wire"
    compatibility = "ホストは led、rgb、または status を送り、不明な行には err を返す"
    delivery = "ホストがポートを開くたびに、改行で終わるコマンドを一つ送る"
    title = "シリアルコマンド行"
    statement = "ホストは USB シリアルへ led、rgb、または status の一行を書いて LED を制御する。"
    preserves = [ref.invariant("stale_timestamp_dropped")]
}

ael.Component("firmware") {
    runtime = "atoms3_arduino"
    title = "デバイスのファームウェア"
    statement = "AtomS3 Lite のセッション表、シリアル解析、LED 描画ループを持つ。"
    implements = [ref.interface("serial_commands")]
    satisfies = [ref.requirement("glanceable_status"), ref.requirement("session_isolation")]
    preserves = [ref.invariant("wait_priority"), ref.invariant("stale_timestamp_dropped")]
}

ael.Component("host_transport") {
    runtime = "python3_cli"
    title = "ホストのシリアル送信"
    statement = "Espressif の USB ポートを見つけ、ロックし、シリアルコマンドを一行書く。"
    consumes = [ref.interface("serial_commands")]
    satisfies = [ref.requirement("hook_fail_open")]
    uses = [ael.Use(ref.component("firmware")) {
        purpose = "ファームウェアがセッション状態または RGB 状態へ解析するシリアル行を一つ書く。"
        via = [ref.interface("serial_commands")]
    }]
}

ael.Component("claude_hooks") {
    runtime = "bash_hook"
    title = "Claude Code のフック"
    statement = "Claude Code のフックイベントを LED 状態へ写し、ダイアログ中は wait を保つ。"
    uses = [ael.Use(ref.component("host_transport")) {
        purpose = "デバイスの応答を読まずに、写した LED 状態を送る。"
        parts = [ref.component("host_transport").operation("send_line")]
    }]
    satisfies = [ref.requirement("glanceable_status"), ref.requirement("hook_fail_open")]
}

ael.Component("cursor_hooks") {
    runtime = "bash_hook"
    title = "Cursor のフック"
    statement = "Cursor のフックイベントを LED 状態へ写し、権限に関与しない JSON を返す。"
    uses = [ael.Use(ref.component("host_transport")) {
        purpose = "JSON 応答を選んだあとで、写した LED 状態を送る。"
        parts = [ref.component("host_transport").operation("send_line")]
    }]
    satisfies = [ref.requirement("glanceable_status"), ref.requirement("hook_fail_open")]
    preserves = [ref.invariant("cursor_permission_neutral"), ref.invariant("cursor_session_prefix")]
}

ael.Component("host_tools") {
    runtime = "bash_cli"
    title = "ホストの試験ツール"
    statement = "手動の LED 確認、デモ再生、ホスト側のフック判定を動かす。"
    uses = [
        ael.Use(ref.component("host_transport")) {
            purpose = "共有のシリアル補助を通して status、led、rgb コマンドを送る。"
            parts = [ref.component("host_transport").operation("send_line")]
        },
        ael.Use(ref.component("claude_hooks")) {
            purpose = "固定の JSON に対して Claude のフックスクリプトを実行する。"
        },
        ael.Use(ref.component("cursor_hooks")) {
            purpose = "Cursor のフックスクリプトを実行し、その JSON 応答を調べる。"
        },
    ]
}

ael.State(ref.component("firmware"), "session_table") {
    form = "model"
    persistence = "memory"
    access = "owner_only"
    concurrency = "single_owner"
    title = "セッション状態表"
    statement = "ファームウェアは生きているセッションを最大8件保持し、表示優先度で集約する。"
    description = "セッション ID が無いときは default になる。default は2分で失効し、ほかのセッションは10分で失効する。表がいっぱいのときは、最後に見た時刻が最も古いスロットを再利用する。"
    preserves = [ref.invariant("wait_priority")]
}

# === 振る舞い ==========================================================

ael.Operation(ref.component("firmware"), "apply_led") {
    interface = ref.interface("serial_commands")
    title = "LED 状態の適用"
    statement = "ファームウェアは led 行からセッション状態を一つ保存するか、古いタイムスタンプを無視する。"
    writes = [ref.component("firmware").state("session_table")]
    effects = ["io"]
    errors = {
        unknown_state = "行は拒否され、セッション表は変わらない。"
        stale = "より古い正のタイムスタンプは、セッションの生存だけを更新する。"
    }
    preserves = [ref.invariant("wait_priority"), ref.invariant("stale_timestamp_dropped")]
    satisfies = [ref.requirement("session_isolation")]
}

ael.Operation(ref.component("firmware"), "render_loop") {
    title = "LED 描画ループ"
    statement = "ファームウェアのループはシリアルのバイトを読み、ブロックせずに集約した LED を描く。"
    reads = [ref.component("firmware").state("session_table")]
    effects = { has = ["io"], forbids = ["blocking"] }
    preserves = [ref.invariant("wait_priority")]
    satisfies = [ref.requirement("glanceable_status")]
}

ael.Operation(ref.component("host_transport"), "send_line") {
    interface = ref.interface("serial_commands")
    title = "シリアル一行の送信"
    statement = "補助プログラムはポートをロックし、コマンドを一つ書き、フックの期限以内に戻る。"
    effects = ["io", "blocking"]
    errors = {
        missing_port = "補助プログラムは非ゼロで終了し、フックは続行する。"
        deadline = "ロック、オープン、書き込みは1秒で止まる。"
    }
    satisfies = [ref.requirement("hook_fail_open")]
}

ael.Operation(ref.component("claude_hooks"), "map_event") {
    title = "Claude フックイベントの対応づけ"
    statement = "Claude のフックはイベント一つを LED 状態へ写し、ダイアログが開いている間は wait を保つ。"
    calls = [ref.component("host_transport").operation("send_line")]
    effects = ["io"]
    errors = {
        missing_sender = "led_send.py が無いときは、フックは送らずに戻る。"
        send_failure = "シリアルの失敗は無視し、Claude Code が続けられるようにする。"
    }
    satisfies = [ref.requirement("glanceable_status"), ref.requirement("hook_fail_open")]
}

ael.Operation(ref.component("cursor_hooks"), "map_event") {
    title = "Cursor フックイベントの対応づけ"
    statement = "Cursor のフックはイベント一つを LED 状態へ写し、権限に関与しない JSON 応答を出す。"
    calls = [ref.component("host_transport").operation("send_line")]
    effects = ["io"]
    post = ["stdout は {} または {\"continue\":true} であり、permission を含めない。"]
    errors = {
        invalid_json = "フックはそれでも {} を出し、ゼロで終了する。"
        send_failure = "JSON 応答を選んだあと、シリアルの失敗は無視する。"
    }
    preserves = [ref.invariant("cursor_permission_neutral"), ref.invariant("cursor_session_prefix")]
    satisfies = [ref.requirement("glanceable_status"), ref.requirement("hook_fail_open")]
}

ael.Flow("hook_to_led") {
    mode = "pipeline"
    trigger = "Claude Code または Cursor のフックが発火するか、ホストツールが一行を送る。"
    title = "フックイベントから LED へ"
    statement = "ホストのイベントはシリアル一行になり、セッション更新になり、集約した LED になる。"
    steps = [
        ref.component("claude_hooks").operation("map_event"),
        ref.component("cursor_hooks").operation("map_event"),
        ref.component("host_transport").operation("send_line"),
        ref.component("firmware").operation("apply_led"),
        ref.component("firmware").operation("render_loop"),
    ]
    satisfies = [ref.requirement("glanceable_status"), ref.requirement("session_isolation")]
    preserves = [ref.invariant("wait_priority")]
}

# === 判断 ==============================================================

ael.Decision("usb_serial_runtime") {
    title = "実行時は USB シリアル"
    statement = "AtomS3 Lite は WiFi の HTTP ではなく、ネイティブ USB シリアルで動かす。"
    rationale = "AtomS3 Lite には USB-UART のリセット回路が無いので、ポートを開いてもセッション状態を保てる。USB にすると、実行時の経路から WiFi の資格情報も外れる。"
    motivated_by = [ref.requirement("glanceable_status"), ref.constraint("atoms3_usb_serial")]
    governs = [ref.component("firmware"), ref.component("host_transport"), ref.interface("serial_commands")]
    assumes = [ref.assumption("atoms3_open_keeps_uptime")]
    rejected_alternatives = {
        atom_lite_serial = "Atom Lite の USB-UART 配線は、ホストがポートを開くたびにマイコンをリセットする。"
        wifi_http = "WiFi には資格情報、到達できる IP、それに以前の FastLED 更新で LED の更新が止まったあとも動き続けうる Web サーバが必要だった。"
    }
}

ael.Decision("firmware_owns_sessions") {
    title = "セッションはファームウェアが持つ"
    statement = "ボードがセッションごとの状態を保持し、ホストはイベントをシリアル一行へ写すだけにする。"
    rationale = "そうしないと、同時に動くフックがホスト側の一つの色を上書きする。デバイス側で集約すれば wait が見えたままになる。"
    motivated_by = [ref.requirement("session_isolation"), ref.invariant("wait_priority")]
    governs = [ref.component("firmware"), ref.component("firmware").state("session_table")]
    rejected_alternatives = {
        host_side_color = "最後に終わったフックが、別セッションの wait を隠してしまう。"
    }
}

ael.Decision("open_write_close") {
    title = "開いて書き、閉じる"
    statement = "ホストの送信は毎回、ロックの下でシリアルポートを開き、一行書き、閉じる。"
    rationale = "常駐デーモンにはプロセスの監視が要る。フックごとに開く方式なら、導入と失敗時の扱いが小さく済む。"
    motivated_by = [ref.requirement("hook_fail_open"), ref.constraint("hook_time_budget")]
    governs = [ref.component("host_transport")]
    rejected_alternatives = {
        resident_daemon = "ポートを長く持ち続ける所有者は、フックに不要な寿命管理とクラッシュ復旧を増やす。"
    }
}

ael.Decision("cursor_json_only") {
    title = "Cursor には権限を含まない JSON"
    statement = "Cursor のフックは常にゼロで終了し、ツール権限を決めない JSON を出す。"
    rationale = "permission フィールド、余分な stdout、非ゼロ終了は、Cursor のツール呼び出しを止めうる。"
    motivated_by = [ref.invariant("cursor_permission_neutral")]
    governs = [ref.component("cursor_hooks"), ref.component("cursor_hooks").operation("map_event")]
    rejected_alternatives = {
        permission_reply = "allow、deny、ask を返すと、LED フックが Cursor の権限経路の一部になる。"
    }
}

ael.Decision("reject_stale_timestamps") {
    title = "古いタイムスタンプを拒否する"
    statement = "ファームウェアは、正のタイムスタンプが最後に適用したものより古いセッション更新を捨てる。"
    rationale = "非同期の Claude フックは PermissionRequest のあとに PreToolUse を届けることがあり、そうしないと wait が消える。"
    motivated_by = [ref.invariant("stale_timestamp_dropped")]
    governs = [ref.component("firmware").operation("apply_led")]
    rejected_alternatives = {
        last_write_wins = "並べ替えられた非同期フックは、権限ダイアログがまだ開いているのに tool を表示しうる。"
    }
}

ael.Assumption("atoms3_open_keeps_uptime") {
    title = "ポートを開いても稼働時間は続く"
    statement = "AtomS3 Lite のシリアルポートを開いて閉じても、ファームウェアの稼働時間は続く。"
    if_broken = "フックのたびにボードが再起動し、セッション表が消える。"
}

ael.Assumption("claude_deny_in_transcript") {
    title = "拒否はトランスクリプトに残る"
    statement = "Claude Code での手動の拒否や中断は、セッションのトランスクリプト JSONL に記録される。"
    if_broken = "次のプロンプト、マーカーの TTL、またはセッション失効まで wait が残る。"
}

# === 対応づけ ==========================================================

impl.Bind(ref.component("firmware")) {
    owns = [impl.glob("src/main.cpp"), impl.glob("platformio.ini")]
    code = [impl.file("src/main.cpp", purpose = "セッション表、シリアル解析、集約、LED 描画ループ。")]
}

impl.Bind(ref.component("host_transport")) {
    owns = [impl.glob("led_send.py")]
    code = [
        impl.symbol("find_port", file = "led_send.py"),
        impl.symbol("acquire_lock", file = "led_send.py"),
        impl.symbol("open_serial", file = "led_send.py"),
        impl.symbol("build_line", file = "led_send.py"),
        impl.symbol("main", file = "led_send.py"),
    ]
}

impl.Bind(ref.component("claude_hooks")) {
    owns = [impl.glob("led.sh")]
    code = [impl.file("led.sh", purpose = "Claude のセッション対応づけ、ダイアログマーカー、トランスクリプト監視。")]
}

impl.Bind(ref.component("cursor_hooks")) {
    owns = [impl.glob("cursor-led.sh"), impl.glob("cursor-hooks.example.json")]
    code = [impl.file("cursor-led.sh", purpose = "Cursor のイベント対応づけと、権限に関与しない JSON 応答。")]
}

impl.Bind(ref.component("host_tools")) {
    owns = [impl.glob("led-test.sh"), impl.glob("led-demo.sh"), impl.glob("test-hooks.sh")]
}

impl.Bind(ref.interface("serial_commands")) {
    code = [
        impl.file("src/main.cpp", purpose = "status、led、rgb の行を解析する。"),
        impl.symbol("build_line", file = "led_send.py", purpose = "led、rgb、または status のホスト側シリアル行を組み立てる。"),
    ]
}

impl.Bind(ref.component("firmware").state("session_table")) {
    code = [impl.file("src/main.cpp", purpose = "メモリ上のセッション枠と集約を保持する。")]
}

impl.Bind(ref.component("firmware").operation("apply_led")) {
    code = [impl.file("src/main.cpp", purpose = "led 行、セッション ID、タイムスタンプを適用する。")]
}

impl.Bind(ref.component("firmware").operation("render_loop")) {
    code = [impl.file("src/main.cpp", purpose = "シリアル入力を読み、LED を描く、ブロックしないループ。")]
}

impl.Bind(ref.component("host_transport").operation("send_line")) {
    code = [impl.symbol("main", file = "led_send.py")]
}

impl.Bind(ref.component("claude_hooks").operation("map_event")) {
    code = [impl.file("led.sh")]
}

impl.Bind(ref.component("cursor_hooks").operation("map_event")) {
    code = [impl.file("cursor-led.sh")]
}

impl.Bind(ref.requirement("hook_fail_open")) {
    verified_by = [impl.file("test-hooks.sh", purpose = "存在しない ATOM_PORT、保持したシリアルロック、オープン後に書き込めない疑似端末のそれぞれで、led_send.py が諦めて非ゼロ終了し、led.sh と cursor-led.sh が成功終了することを確かめる。Cursor の stdout は permission の無い JSON のままである。")]
}

impl.Bind(ref.requirement("glanceable_status")) {
    verified_by = [impl.file("test-hooks.sh", purpose = "疑似端末でシリアル行を捕捉し、Claude の wait と led.sh err、Cursor の wait、プロンプトから tool、停止の completed から done、停止の error から err への対応を確かめる。")]
    unverified = [impl.Gap { reason = "物理 LED の色や呼吸のタイミングを見る自動チェックは無い。" }]
}

impl.Bind(ref.invariant("cursor_permission_neutral")) {
    verified_by = [impl.file("test-hooks.sh", purpose = "Cursor フックの stdout が permission フィールドの無い JSON オブジェクト一つであることを確かめ、permission の allow 応答を拒否する。")]
}

impl.Bind(ref.invariant("cursor_session_prefix")) {
    verified_by = [impl.file("test-hooks.sh", purpose = "80文字の Cursor conversation_id を送り、シリアルの sid が47文字で cur- から始まることを確かめる。")]
}

impl.Bind(ref.invariant("wait_priority")) {
    unverified = [impl.Gap { reason = "test-hooks.sh は接続中のボードで state=wait を要求できるが、wait の隣に tool または done の生きたセッションをもう一つ置くことは無い。" }]
}

impl.Bind(ref.invariant("stale_timestamp_dropped")) {
    unverified = [impl.Gap { reason = "より新しい wait のタイムスタンプのあとで、より古い tool のタイムスタンプをファームウェアの解析へ送る自動試験は無い。" }]
}

impl.Bind(ref.constraint("pinned_firmware_build")) {
    unverified = [impl.Gap { reason = "test-hooks.sh は platformio.ini を読まず、ファームウェアもコンパイルしない。" }]
}

impl.Bind(ref.constraint("no_blocking_loop")) {
    unverified = [impl.Gap { reason = "loop() に delay() があるかを調べる試験も、アニメーション中にシリアルの読み取りが続くことを示す試験も無い。" }]
}
