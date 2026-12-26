# Domain Docs

コードベースを探索するとき、エンジニアリングスキルがこのリポジトリのドメイン文書をどう読むか。

## 探索の前に読むもの

- リポジトリルートの **`GLOSSARY.md`**、または
- ルートに **`GLOSSARY-MAP.md`** がある場合はそれを読む。コンテキストごとの `GLOSSARY.md` を指している。話題に関係する各ファイルを読む。
- **`docs/adr/`**: これから触る領域に関係する ADR を読む。multi-context のリポジトリでは、コンテキスト固有の決定として `src/<context>/docs/adr/` も見る。

これらのファイルがなくても、**黙って進む**。不在を指摘しない。先に作れとも言わない。`/domain-modeling` スキル（`/grill-with-docs` と `/improve-codebase-architecture` から到達する）が、用語や決定が実際に固まったときに遅延作成する。

## ファイル構成

Single-context のリポジトリ（ほとんどのリポジトリ）:

```
/
├── GLOSSARY.md
├── docs/adr/
│   ├── 0001-event-sourced-orders.md
│   └── 0002-postgres-for-write-model.md
└── src/
```

Multi-context のリポジトリ（ルートに `GLOSSARY-MAP.md` がある）:

```
/
├── GLOSSARY-MAP.md
├── docs/adr/                          ← システム全体の決定
└── src/
    ├── ordering/
    │   ├── GLOSSARY.md
    │   └── docs/adr/                  ← コンテキスト固有の決定
    └── billing/
        ├── GLOSSARY.md
        └── docs/adr/
```

## 用語集の語彙を使う

出力がドメイン概念を名指しするとき（Issue のタイトル、リファクタ提案、仮説、テスト名）、`GLOSSARY.md` で定義された用語を使う。用語集が明示的に避ける同義語に流れない。

必要な概念がまだ用語集にないときは合図である。プロジェクトが使わない言葉を発明している（見直す）か、本当の欠落がある（`/domain-modeling` 向けにメモする）。

## ADR との矛盾を指摘する

出力が既存の ADR と矛盾するときは、黙って上書きせず、明示する。

> _ADR-0007（event-sourced orders）と矛盾するが、次の理由で再検討する価値がある…_
