# Claude Code on the web で開発する

claude.ai/code のクラウドセッションで mbt-mmm を開発するための準備と使い方。作業のルールは AGENTS.md（特に §2）、進捗は PROGRESS.md の冒頭にある。構成は mbt-map の `docs/dev/CLOUD.md` に合わせている。

## 1. 環境を作る（最初に一度）

claude.ai/code でこのリポジトリの環境を作り、次のように設定する。

### ネットワーク

「Network access」を **Custom** にし、「Also include default list of common package managers」にチェックを入れたうえで、次のドメインを追加する。

```
cli.moonbitlang.com
mooncakes.io
download.mooncakes.io
cdn.playwright.dev
playwright.download.prss.microsoft.com
```

- `cli.moonbitlang.com`：MoonBit のツールチェーン（バージョンと sha256 は `scripts/toolchain.env` で固定）。`mooncakes.io`、`download.mooncakes.io`：MoonBit の依存。
- Playwright の 2 つ：npm パッケージをブラウザで検証する `bench/checks/chromium.mjs`（COMMANDS.md "npm"）が使う。既定の Setup script が入れるのは Chromium だけ。Firefox と WebKit で確認するときは、セッションの中で `scripts/setup.sh --all-browsers` を実行してから、`BROWSER=firefox node bench/checks/chromium.mjs`（WebKit は `BROWSER=webkit`）を実行する。環境「mbt-mmm」には 2026-12-11 に追加済み。
- GitHub、npm、PyPI は既定の一覧に入っている。

実データの取得先は追加しない。クラウドのセッションに顧客のデータを置かない（AGENTS.md §8.4）。

### セットアップ

環境の「Setup script」に次を設定する。セッションのコンテナが新しく作られるたびに `scripts/setup.sh` が実行される。

```bash
#!/bin/bash
cd "$(git rev-parse --show-toplevel 2>/dev/null || echo .)" && [ -x scripts/setup.sh ] && scripts/setup.sh || true
```

SessionStart フックは使っていない。リポジトリの `.claude/settings.json` にはプラグインの設定だけがあり、セットアップは上の Setup script が行う。再開したセッションでも自動で実行したい場合は、次の `hooks` を `.claude/settings.json` に手動で追加してコミットする（Claude は自分の設定を書き換えられない）。

```json
"hooks": {
  "SessionStart": [
    {
      "matcher": "startup|resume",
      "hooks": [
        {
          "type": "command",
          "command": "if [ \"$CLAUDE_CODE_REMOTE\" = \"true\" ]; then \"$CLAUDE_PROJECT_DIR\"/scripts/setup.sh > /tmp/mbt-mmm-setup.log 2>&1 || echo 'scripts/setup.sh failed: see /tmp/mbt-mmm-setup.log' >&2; fi",
          "timeout": 600
        }
      ]
    }
  ]
}
```

## 2. セッションを始める

最初の指示の例：

> AGENTS.md と PROGRESS.md を読んで、「現在の状況」の次のステップを進めてください。

- セッションはまず `moon version` で準備ができているかを確認し、できていなければ `scripts/setup.sh` を実行する。
- `scripts/setup.sh` は、固定した MoonBit のツールチェーンを sha256 を照合してインストールし、`npm/`・`bench/` に `package-lock.json` があれば `npm ci` を行い、Chromium をインストールする（`--no-browser` で省略できる）。`--python` を付けると、参照実装の環境（`.venv`）も作る。何度実行してもよく、CI も同じスクリプトを使う。
- 進め方はローカルと同じ（AGENTS.md §2）：関連する作業をまとめて PR を出し、変更に関係する CI が通ったら日本語で報告して止まる。「マージしました」を受けて次へ進む。

## 3. クラウドでできないこと

- **時間の計測**（サンプラーの所要時間、結果が出るまでの時間）：PROGRESS に載せる数字は、開発機で測ったものだけにする（VISION §2）。目標は利用者のブラウザでの速さで、その目安にできるのは開発機だけだからである。クラウドは割り当てられる CPU がセッションごとに変わり、ほかの利用者と共有もしているので、以前の数字とは比べられない。計測が必要なときは、報告にそう書く。
  - ただし、回帰チェックはクラウドでもしてよい。
    - 同じセッションの中での比較：変更の前と後を同じコンテナで交互に数回ずつ実行し、比率で報告する。PROGRESS には載せない。小さな差はほかの負荷に埋もれるので、判定には使わない。
    - マシンに依存しない指標：勾配の評価回数、木の深さ、勾配 1 回あたりの `ess_bulk`、wasm のサイズ。これらは記録してよい。
- **moonbit-skills プラグイン**：クラウドでは読み込まれない。API は `moon ide doc`、生成された `.mbti`、docs.moonbitlang.com で確認する。
- **Agent-Skills のスキル**（`refactoring-review`、`mutation-testing`、`security-check`）：開発機の `~/.claude/skills/` にあり、クラウドでは使えない（`t-ujiie-g/Agent-Skills` は非公開）。クラウドでのレビューは AGENTS.md §7・§8 のチェックリストに沿って行う。ミューテーションテストは同梱のスクリプトが必要なので、開発機で行う。
- **ローカルの自動メモリ**：クラウドでは使えない。継続して守るルールは AGENTS.md §2 に書く。
- **実データでの確認**：しない。合成データ（`bench/fixtures/synthetic/`）だけを使う。開発機で確認すべきことが出てきたら、PROGRESS.md の「次にやること」に追記する。
- **GitHub の一部の操作**：`gh pr create` / `gh pr checks` がプロキシで失敗したら REST API を使う（`gh api repos/<owner>/<repo>/pulls -f title=... -f head=<branch> -f base=main -f body=...`、`gh api repos/<owner>/<repo>/commits/<sha>/check-runs`）。

## 4. ツールチェーンを上げるとき

`scripts/toolchain.env` の `MOONBIT_VERSION` と 2 つの sha256 を書き換える。CI も Web の環境も同じファイルを読む。上げるかどうかはユーザーが決め、上げたら PROGRESS.md にバージョンを記録する（AGENTS.md §8.1）。
