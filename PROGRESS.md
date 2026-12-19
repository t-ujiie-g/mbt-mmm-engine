# PROGRESS

エンジンと npm パッケージ `mbt-mmm` の現状、決めたこと、未解決の課題を置く。計画と、その元になった決定は [VISION.md](docs/dev/VISION.md) にある。計画の文書は日本語で書く（AGENTS.md §2）。

## 現在の状況（2026-12-19）

- **いま**：0.1.0 のステップ 1-2（保存を npm から外す）が済んだ（下の「保存をアプリに移す」）。次はステップ 2（地域階層モデル）の範囲、手順、完了条件を決める（「次にやること」の 1）。
- ステップ 1-1（移行と CI、PR #1）の後、ステップ 1-2 の前に、プロジェクト全体のリファクタリングを 5 つのステップで行った。
  - PR #2：MoonBit のエンジン（定数、重複、機能ごとのファイル、コメント）。
  - PR #3：ゴールデンを `testdata` に 1 回だけ埋め込み、Python の参照実装をパッケージごとに分けた。
  - PR #4：npm パッケージと Worker のグルーコード。
  - PR #5：計測スクリプトを目的ごとに整理した。
  - PR #6：文書の手直し（日本語の用語をそろえ、元のリポジトリの名残を除いた）と、コメント・docstring を 3 行以内にした。
- **移したもの**（ステップ 1-1）：アプリと一緒に開発していたリポジトリから、履歴を引き継がずに移した。MoonBit の 11 パッケージ（`num`、`transform`、`model`、`sampler`、`diagnostics`、`post`、`reliability`、`table`、`testdata`、`wasmio`、`engine_worker`）、Python の参照実装とテスト（`bench/reference/`）、ゴールデン（`bench/golden/`）、合成データ（`bench/fixtures/synthetic/`）、計測スクリプトと結果（`bench/`）、npm パッケージ（`npm/`）、英語の文書（`docs/dev/`）。
- **移していないもの**：アプリ（React の画面とその検査）、これまでの PROGRESS.md（下の「これまでの記録」）。
- **エンジンでできること**：Meridian に沿った全国モデル（幾何減衰のアドストック、Hill 関数による飽和、ROI に置く事前分布、リーチとフリークエンシー、オーガニック施策、件数の KPI）、NUTS サンプラーと診断、貢献・ROI・反応曲線、信頼度ラベル、予算配分、将来予測、次の打ち手の試算、イベント評価、期間別の集計・期間別の反応曲線・予算シミュレーション、CSV からの表の作成、結果ファイル。
- **未検証のこと**：
  - Meridian とは、全国モデルについてソース（コミット `03e356b`、版 2.2.2）を 1 行ずつ突き合わせた（MODEL.md "Differences from Meridian"）。Meridian そのものは実行していない。
  - nuts-rs は v0.19.0 を読んだが、実行していない。正しさの根拠は、正規分布での復元と PyMC との比較。

## エンジン 0.1.0 の進み具合

各ステップの中身と決めたこと（2026-12-19、ユーザー判断）は VISION §8「エンジン 0.1.0」にある。

| ステップ | 状況 |
|---|---|
| 1-1 移行と CI | 済み（PR #1） |
| 全体のリファクタリング | 済み（PR #2〜#6） |
| 1-2 保存を npm から外す | 済み |
| 2 地域階層モデル | 次。初めにブラウザでの速さを開発機で測る |
| 3 フルファネル MMM | 未着手 |
| 4 公開の形 | 未着手（下の「公開に足りないもの」） |
| 5 レビューと公開 | 未着手 |

## 保存をアプリに移す（ステップ 1-2、2026-12-19）

端末内の保存を npm パッケージから外した（VISION §7「npm で公開するのは計算の部分だけ」）。保存はアプリの側に置く。このリポジトリには写しを残さない。

- **アプリへの申し送り**：外したファイルの最後の版は、この PR の親にあたる main のコミット `73f6698` にある。アプリのリポジトリへは、そこから写す。
  - `npm/src/store.ts`（`Store`：OPFS のプロジェクト、元ファイル、準備した表、Run、永続化の確認）、`npm/src/container.ts`（プロジェクトファイル、`MAX_PROJECT_BYTES`）、`npm/src/templates.ts`（テンプレート）とそのテスト（`npm/test/store.test.ts`、`templates.test.ts`）。
  - Worker の `read`・`write`（`npm/src/worker.ts` の `storeOps`、`storeQueue`、`isPath`）、`limits.ts` の `MAX_TEMPLATES`・`MAX_TEMPLATE_KEY`・`MAX_TEMPLATE_VALUE_BYTES`・`MAX_TEMPLATES_FILE_BYTES`。
  - 保存した JSON を読み戻して検査する関数（`validate.ts` の `model`、`preparedTable`、`results` と、その下の `modelChannel`、`preparedChannel`、`channelResults`、`runLayers` など）。アプリに移すと決めた（2026-12-19、ユーザー判断）。npm の `validate.ts` には、結果ファイルの読み戻し（`readResultFile`）が使う検査だけを残した。
  - 保存の検査：`bench/checks/chromium_page.js` の `storeRun`、`reopen`、`templates` と、`chromium.mjs` の対応する部分。WebKit を専用のプロファイルで起動していたのは OPFS のためだったので、普通のコンテキストに戻した。
  - 仕様：FORMATS.md "On-device storage" の旧版（ディレクトリの構成、プロジェクトファイルの形式、テンプレートの上限、読み戻しの検査）と、TOOLCHAIN.md "Browser storage" でブラウザごとに確かめることの一覧。
- **公開する API の変更**：`Store` と型 `ProjectInfo`・`RunConfig`・`SourceInfo`・`StoredRun`・`StoredRunInfo`・`StoreOptions`・`Template`、定数 `MAX_PROJECT_BYTES` と `MAX_TEMPLATE*` の 4 つを export から外した。`Results.layers` は必須にした（`summarise` は常に付ける。省かれるのは保存してあった古い Run だけだった）。それに合わせて、`layered` の「layers のない Run」の検査と、`baseline_share`・`kpi_like_controls` の「古い Run では NaN・空」という説明を除いた。アプリが古い Run を読むときは、読み戻しの側で補うか拒む。
- **計測**：`bench/timing/npm.mjs` から、保存したプロジェクトを開き直す計測を外した（実行と計画、配布物のサイズは残す）。コミット済みの `bench/results/npm_timing.json` は書き換えていないので、`reopen` は保存が npm にあったときの値のまま残る。
- npm のテストは 49 件から 29 件になった（`store.test.ts`・`templates.test.ts` の 16 件と、保存の読み戻しを通していた 4 件（`layers.test.ts` の 3 件、`model.test.ts` の 1 件）を外した。`mediaModel` の group は残りのテストで確かめている）。

## 決めること

1. Meridian を動かして数値を照合するか。今は、移植元は読むだけで実行しない（AGENTS.md §8.1）。
2. 地域データの単位（都道府県か、テレビのエリアか）と、所要時間の目標。ステップ 2 の初めに、開発機で測ってから決める。
3. npm で `mbt-mmm` の名前が空いているか（未確認）。公開の前に確かめる。著作権者の名義は、npm パッケージも t-ujiie-g に決めた（2026-12-19、ユーザー判断。VISION §7）。
4. これまでの記録（下の節）を、このリポジトリに持ってくるか。
5. `bench/results/`（計測結果、約 12 MB）を、公開するリポジトリに置き続けるか。

## 売上以外の効果（2026-12-19）

0.1.0 にフルファネル MMM を入れることになった検討。

- きっかけ：マーケティングは売上のためだけのものではない。認知のように別の目的もあり、結果としてそうした効果が出ることもある。売上以外の効果も分かれば、投資の意味を説明しやすい。
- 測れるものはファネルの 4 段階に分かれ、確からしさが違う。
  - リーチ：リーチ数とフリークエンシー。配信実績なので、計算だけで確か。
  - 認知：認知率などの調査、媒体のブランドリフト調査。持っている会社は少ない。
  - 検索：指名検索、サイト訪問、会員登録。ほぼどの会社も日次で持っている。指名検索は「認知」ではなく「検索」に入る。
  - 購買：売上、件数。今のモデルの対象。

### 検討した型

| 型 | 判断 |
|---|---|
| 指標を並べる（今のモデルを指標ごとに回し、媒体 × 指標の表にする） | アプリ側の案。新しい仮定が要らない |
| 段階をつなぐ（媒体 → 指名検索 → 売上） | エンジンの 0.1.0 に入れる（フルファネル MMM） |
| 認知専用のエンジン | 分けない。代わりに、回答者数と測っていない週を扱う「観測の重み」を今のモデルに足す案がある（未決定） |
| 見えない「ブランドの蓄積」を置き、認知・検索・売上を同時にフィットする | 見送る。2〜3 年の週次データでは、長期の効果をトレンドと区別できない。今のアドストックの上限は 8 週（`MAX_LAG`）で、それより長く残る効果はトレンドに吸収されている |
| 計画的な比較（施策の前後 × 接触者と非接触者、または地域） | 後で。ジオリフト実験とあわせて考える |
| エビデンスの台帳（方法が違っても、効果・90% 区間・信頼度・前提を同じ書式で並べる。媒体の目的ごとの成績表） | アプリの枠組みの案 |
| アプリがデータを持つ | 日本向けの表（暦、媒体の書き出しの列の読み替え）だけ |
| 自動で集める | 分析画面ではやらない（VISION §4-1）。指名検索の語を外部に問い合わせれば、ブランド名が漏れる |

### 似たもの（2026-12-19 に調査）

- 段階をつなぐ型は製品にある：Google Meridian の full-funnel MMM、Recast（因果グラフを先に置き、指名検索を上流の広告の結果として扱う）、サイカの MAGELLAN（「パス解析」。計算の中身は未確認）。
- 見えない蓄積を同時にフィットする型は研究にある：Bruce・Peters・Naik（2012、動的因子モデル。二次資料で確認）、Srinivasan ほか（2010、VAR、60 を超えるブランド）、Ataman ほか（2010、動的線形モデル、5 年・70 ブランド）、Cain（状態空間モデル）。いずれも 1 社分を超えるデータを使う。
- 提供側も限界を書いている。Recast によれば、長期の効果は直接は測れず、間接的に見積もるだけで、認知調査は測定誤差を除くとほとんど動かない。
- 広告弾力性のメタ分析（Sethuraman ほか 2011）：短期 0.12、長期 0.24。
- 端末の中で動くもの、間接や長期の効果に信頼度を付けて出すもの、日本の小規模な広告主向けのものは見つからなかった。
- 出典：
  - <https://developers.google.com/meridian/docs/advanced-modeling/full-funnel>
  - <https://getrecast.com/lower-funnel-channels/>、<https://getrecast.com/long-term-effects-in-mmm-what-you-can-and-cant-really-measure>、<https://getrecast.com/why-brand-effects-are-so-difficult-to-measure-in-mmm>
  - <https://markezine.jp/article/detail/42298>
  - <https://proceedings.emac-online.org/pdfs/A2020-63137.pdf>（Bruce ほかの二次資料）
  - <https://questrompublish.bu.edu/ssrini/jmr2010.pdf>、<https://business.columbia.edu/sites/default/files-efs/pubfiles/936/936.pdf>、<https://ideas.repec.org/a/aza/ama000/y2025v11i1p23-42.html>
  - <https://www.gwern.net/doc/economics/advertising/2011-sethuraman.pdf>（Sethuraman ほか 2011）

## Meridian を読んで分かったこと（コミット `03e356b`、版 2.2.2。`.repos/` で読むだけ）

- 規模：テストを除いて 6 万行を超える Python（モデル 2.7 万行、分析・図・レポート 2.7 万行、データ 0.7 万行ほか）。TensorFlow、JAX、TFP に依存する。こちらのエンジンは、テストと `testdata` を除いて約 1.1 万行。
- 更新の頻度：2025-12-08 の 1.4.0 から 2026-11-25 の 2.2.2 まで、1 年で 16 回リリースしている（2026-09-02 に 2.0.0）。全部を移植すると、追従し続ける仕事になる。
- フルファネル MMM（`demo/Meridian_Full_Funnel.ipynb`）は新しいモデルではなく、同じモデルを 2 回フィットする手順だった。
  - 1 回目：指名検索の量を KPI にして、ブランド広告の効果を出す。
  - 2 回目：売上を KPI にし、指名検索の量をオーガニックの媒体として入れて、飽和を外す（`saturation_spec` の `'none'`。線形）。線形にするのは、予算配分の最適化が成り立つようにするため。
  - 前提：両方のモデルで交絡を測れていることと、間接の経路が実際に強いこと。満たせないなら単一のモデルのほうが確かだと、Google は書いている。
  - こちらに足りないのは、飽和を外す選択肢と、2 つの実行結果の掛け合わせ。
- Meridian にあってこちらに無いもの：地域階層モデル、ノンメディア施策（non-media treatments）、二項型アドストック、任意の事前分布、時変係数（`model/changepoints.py`）、実験結果によるキャリブレーションのモジュール（`model/calibration/`）、モデル品質チェック（`analysis/review/checks.py`：収束、ベースライン、事後予測、フィット、ROI の整合、事前分布と事後分布のずれ、あり得ない ROI、分散の大きさ、バイアスの疑い）。モデル品質チェックは信頼度ラベルの参考になる。
- こちらにあって Meridian に無いもの：季節性の項のあるベースライン（測って決めた違い。MODEL.md "Differences from Meridian"）、将来予測、イベント評価、信頼度ラベル、期間別の集計・反応曲線と予算シミュレーション。

## 公開に足りないもの

VISION §8 の 0.1.0、ステップ 4・5 で埋める。

1. npm パッケージがブラウザ専用（`document.baseURI`、Web Worker、`fetch`）で、Node では動かない。
2. 利用者の環境（Vite、Node）から読み込んだときに、Worker と wasm の場所を解決できるかを確認していない。`"private": true` で、版は 0.0.0。
3. 公開する API の線引き。MoonBit 側は `.mbti` がそのまま約束になる。`testdata`（約 6,000 行の埋め込みデータ）は配布物から外す。
4. 英語の README（使い方の例）、API の説明、変更履歴、版の付け方。
5. 公開の操作。`moon publish --dry-run` と `npm publish --dry-run` まではセッションで用意できる。実際の公開はアカウントを持つ人が行う（取り消しにくい）。
6. 公開前のレビュー（AGENTS.md §7、§8）。ミューテーションテストは開発機で行う。

## これまでの記録

Phase 0〜13（VISION §8）の記録は、アプリと一緒に開発していた元のリポジトリ（非公開）の PROGRESS.md にある。実データで確認した所見を含むので、ここには移していない。決めた結果は MODEL.md と FORMATS.md に、根拠の計測は `bench/results/*.json` にある。文書とコードからその記録を引くのはやめ、結果ファイルと決めた日付で引くようにした（2026-12-19 のリファクタリング）。持ってくるかどうかは決めていない（上の「決めること」の 4）。

## ツールチェーン

- 固定している版は `scripts/toolchain.env`（moonc v1.0.0-rc2、moon 0.1.20261207。2026-12-10 に上げた）。上げるかどうかはユーザーが決める（AGENTS.md §8.1）。

## 次にやること

1. ステップ 2（地域階層モデル）の範囲、手順、完了条件を決める。その前に、Meridian の地域モデルを読む。
2. `npm/` のサイズの検査を、サイズの予算（VISION §2）と一緒に入れる。測るのは開発機。
