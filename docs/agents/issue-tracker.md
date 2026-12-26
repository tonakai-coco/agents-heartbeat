# Issue tracker: GitHub

このリポジトリの課題と仕様は GitHub Issues として置く。操作はすべて `gh` CLI を使う。

## 規約

- **Issue を作る**: `gh issue create --title "..." --body "..."`。複数行の本文は heredoc を使う。
- **Issue を読む**: `gh issue view <number> --json number,title,body,labels,comments`。
- **Issue を一覧する**: `gh issue list --state open --json number,title,body,labels,comments --jq '[.[] | {number, title, body, labels: [.labels[].name], comments: [.comments[].body]}]'`。必要に応じて `--label` と `--state` で絞る。
- **親 Issue のサブ Issue にする**: `gh issue create --parent <parent> ...`、または後から `gh issue edit <parent> --add-sub-issue <child>`（`gh` 2.94 以降）。古い `gh` では `gh api --method POST repos/<owner>/<repo>/issues/<parent>/sub_issues -F sub_issue_id=<child-db-id>`（database id。下の **Blocking** と同じ）。サブ Issue が使えないときは、子の本文先頭に `Part of #<parent>` を置く。
- **Issue にコメントする**: `gh issue comment <number> --body "..."`
- **ラベルを付ける / 外す**: `gh issue edit <number> --add-label "..."` / `--remove-label "..."`
- **閉じる**: `gh issue close <number> --comment "..."`

リポジトリは `git remote -v` から推定する。クローン内で実行すれば `gh` が自動で判断する。

## PR をトリアージ対象にするか

**PRs as a request surface: no.** _（外部 PR を機能要望として扱うなら `yes` にする。`/triage` がこのフラグを読む。）_

`yes` のときは、PR も Issue と同じラベルと状態で扱う。操作は `gh pr` の相当コマンドを使う。

- **PR を読む**: `gh pr view <number> --comments`。差分は `gh pr diff <number>`。
- **トリアージ対象の外部 PR を一覧する**: `gh api --paginate 'repos/{owner}/{repo}/pulls?state=open' --jq '.[] | select(.author_association | IN("OWNER","MEMBER","COLLABORATOR") | not) | {number, title, author: .user.login, author_association, labels: [.labels[].name]}'`。
- **コメント / ラベル / クローズ**: `gh pr comment`、`gh pr edit --add-label` / `--remove-label`、`gh pr close`。

GitHub は Issue と PR で番号空間を共有するので、裸の `#42` はどちらの可能性もある。`gh pr view 42` で解決し、なければ `gh issue view 42` にフォールバックする。

## スキルが「issue tracker に publish する」と言ったとき

GitHub Issue を作る。

## スキルが「該当チケットを取得する」と言ったとき

上の **Issue を読む** と同じ手順で読む。

## Wayfinding 操作

`/wayfinder` が使う。**map** は1つの Issue で、**child** Issue がチケットになる。

- **Map**: `wayfinder:map` ラベルの Issue 1件。Notes / Decisions-so-far / Fog の本文を持つ。`gh issue create --label wayfinder:map`。
- **Child ticket**: map に GitHub サブ Issue としてつなぐ（**親 Issue のサブ Issue にする** を参照）。サブ Issue が無効なときは、map 本文のタスクリストに子を追加し、子の本文先頭に `Part of #<map>` を置く。ラベルは `wayfinder:<type>`（`research` / `prototype` / `grilling` / `task`）。claim したら、担当開発者を assignee にする。
- **Blocking**: GitHub の **ネイティブな Issue 依存関係** が正。UI にも見える表現である。辺を足すには `gh api --method POST repos/<owner>/<repo>/issues/<child>/dependencies/blocked_by -F issue_id=<blocker-db-id>`。`<blocker-db-id>` は blocker の数値 **database id**（`gh api repos/<owner>/<repo>/issues/<n> --jq .id`。`#number` や `node_id` ではない）。GitHub は `issue_dependencies_summary.blocked_by`（開いている blocker だけ。これが実際のゲート）を返す。依存関係が使えないときは、子の本文先頭に `Blocked by: #<n>, #<n>` 行を置く。すべての blocker が閉じたら、チケットは unblock される。
- **Frontier query**: map の開いている子を一覧し（`gh issue list --state open`。map のサブ Issue / タスクリストに絞る）、開いている blocker（`issue_dependencies_summary.blocked_by > 0`、または `Blocked by` 行の開いている Issue）か assignee があるものを除く。map の順で最初のものが勝つ。
- **Claim**: `gh issue edit <n> --add-assignee @me`。セッション最初の書き込み。
- **Resolve**: `gh issue comment <n> --body "<answer>"` のあと `gh issue close <n>`。続けて map の Decisions-so-far に文脈ポインタ（要旨とリンク）を追記する。
