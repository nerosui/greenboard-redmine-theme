# Greenboard — Redmine テーマ

紹介ページ: https://nerosui.github.io/greenboard-redmine-theme/

Redmine 6 / 7 を、すっきりした緑基調のカード型 UI に作り替えるテーマです。
課題の追加・編集をシンプルなフォームにし、コメントは編集モードに入らずに書けます。
カンバン（ボード）、ダッシュボード、プロジェクトホームも使いやすく整えています。

![課題の詳細とコンパクトなコメント欄](docs/screenshots/comment.webp)

| プロジェクトホーム | ボード |
|---|---|
| ![](docs/screenshots/overview.webp) | ![](docs/screenshots/board.webp) |
| 課題の追加 | Wiki |
| ![](docs/screenshots/new-issue.webp) | ![](docs/screenshots/wiki.webp) |

画面の見本データはすべて架空です。スマホ幅（375px）にも対応しています（`docs/screenshots/phone-issues.webp`、`phone-board.webp`）。

## ダークモード

OS の設定がダークのときは、自動で暗い配色になります。マイアカウント → 設定 の「配色」で「自動 / ライト / ダーク」を選べます。
`redmine_greenboard` プラグインがあるとアカウントに保存され、ほかの端末でも同じ配色になります。プラグインが無いときは、ブラウザごとに覚えます。
印刷はいつも明るい配色です。

## 構成

| パス | 内容 |
|---|---|
| `themes/greenboard/` | テーマ本体（ビルド済み）。Redmine の `themes/` に置きます |
| `plugins/redmine_greenboard/` | テーマ用の小さなプラグイン（ダッシュボードのブロック、プロジェクトホームの表示、用語の言い換え、既定値） |
| `src/` | テーマのソース（部品ごとの CSS / JS）と `build.sh` |
| `docs/` | デザイン仕様（`DESIGN.md`）、部品の担当表（`COMPONENTS.md`）、スクリーンショット |
| `site/` | 紹介ページ（GitHub Pages、ビルド済み） |
| `site-src/` | 紹介ページのソースと `build.js` |
| `docker/` | Docker で試すための例（`Dockerfile`、`compose.example.yaml`、`.env.example`） |
| `tests/visual/` | 表示崩れのチェック（主要画面のスクリーンショットと基準画像） |
| `tests/redmine-versions/` | 複数の Redmine バージョンでの動作確認（`docs/REDMINE-VERSIONS.md`） |

## 必要なもの

- Redmine 6.0 以上（6.1 と 7.0 で確認）
- ボード（カンバン）を使う場合: [redmine_issues_panel](https://github.com/redmica/redmine_issues_panel)（v1.2.2 で確認）
- テーマだけでも見た目は変わりますが、ダッシュボードのブロックや用語の言い換え（チケット→課題、バージョン→マイルストーン など）は
  `redmine_greenboard` プラグインが必要です

## インストール

リリース（[Releases](https://github.com/nerosui/greenboard-redmine-theme/releases) の `greenboard-x.y.z.zip`、またはタグ `vx.y.z`）から取得すると、
動作を確かめた版をそろって入れられます。変更点は [CHANGELOG.md](CHANGELOG.md) にあります。

1. `themes/greenboard` を Redmine の `themes/` に、`plugins/redmine_greenboard` を `plugins/` にコピーします。
2. （ボードを使う場合）`redmine_issues_panel` を `plugins/` に入れます。
3. Redmine のディレクトリで `bin/rails redmine:plugins:migrate RAILS_ENV=production` を実行し、Redmine を再起動します。課題キー（`DEMO-5`）のプロジェクトごとの番号を保存する表を作り、既存の課題に作成順で番号を振ります。
4. 管理 → 設定 → 表示 → テーマ で「Greenboard」を選びます。

### Docker で試す

```bash
cp docker/.env.example docker/.env   # DB_PASSWORD と SECRET_KEY_BASE を設定する
docker compose -f docker/compose.example.yaml up -d --build
```

`http://localhost:3000` を開き、管理者でログインしてテーマを選んでください。
既定では Redmine 7 で起動します。Redmine 6 で試すときは `docker compose -f docker/compose.example.yaml build --build-arg REDMINE_IMAGE=redmine:6` でビルドしてください。

## ステータスとトラッカーの色

ステータスとトラッカーの色は「管理 → プラグイン → Greenboard → 設定」で変えられます。あとから追加したステータスやトラッカーにも色を付けられます（`redmine_greenboard` プラグインの機能です。プラグインが無いときは Redmine の日本語の既定データの ID に合わせた色になります）。

## ほかのツールからの移行

「管理 → 移行」で、Backlog・Jira・GitLab・Asana の課題を取り込んだり、各ツール向けの CSV を書き出したりできます（`redmine_greenboard` プラグインの機能です）。

| | CSV ファイルで取り込む | API でつないで取り込む |
|---|---|---|
| Backlog | 課題一覧の CSV 出力 | API キー |
| Jira Cloud | 「CSV（すべてのフィールド）」 | メールアドレス + API トークン |
| GitLab | 課題一覧の「Export as CSV」 | アクセストークン（`read_api`） |
| Asana | プロジェクトの「CSV でエクスポート」 | 個人アクセストークン |

- CSV で取り込めるのは、元の CSV に入っている項目です。Jira と Backlog の CSV はコメントも取り込みます。GitLab と Asana の CSV にはコメントが入っていません。
- API でつなぐと、コメント・添付ファイル・マイルストーン・親子関係まで移します。API キーは読み込みのあいだだけ使い、Redmine には保存しません。
- 課題のほかに、次のものも取り込めます。

  | | 作業時間 | 課題同士の関連 | Wiki・ファイル |
  |---|---|---|---|
  | Backlog | 実績時間（課題ごとの合計） | 関連課題 | Wiki・ドキュメント・共有ファイル（API のみ） |
  | Jira | 作業ログ（CSV の「Log Work」も可） | ブロック・重複・複製・関連 | — |
  | GitLab | 時間記録（GraphQL が使えないときは合計） | 関連・ブロック（API のみ） | Wiki（API のみ） |
  | Asana | 時間記録（有料プランのみ。API のみ） | 依存関係（ブロック） | — |

  作業時間は Redmine の「作業時間」、関連は「関連する課題」、Wiki とドキュメントはプロジェクトの Wiki、共有ファイルは「ファイル」に入ります。Backlog 記法で書かれたプロジェクトは、Markdown に変換して取り込みます。
- 取り込む前に、トラッカー・ステータス・優先度・ユーザーの対応付けを画面で確かめられます（同じ名前や、よくある言い方から自動で候補を選びます）。
- 作成日・更新日・完了日は元のツールの日時のまま登録し、通知メールは送りません。
- 移行元の課題キーをカスタムフィールド「移行元キー」に記録するので、同じ課題を二重に取り込みません。
- 書き出しは、各ツールの CSV インポートで読み込める形式です（Backlog の「課題の一括登録」、Jira の CSV インポート、GitLab の課題インポート、Asana の CSV インポート）。

取り込みはバックグラウンドで動きます。途中で Redmine を再起動すると止まり、30 分後に「失敗」と表示されます。読み込んだデータは残っているので、その画面からもう一度取り込めます（取り込み済みの課題は飛ばします）。

## コミットと課題の結び付け

Redmine のリポジトリ機能で、コミットメッセージに `refs #21` と書くと課題 #21 に結び付きます。
`redmine_greenboard` プラグインを入れると、画面に出る課題キーの形（`refs DEMO-21`、`fixes MY-PROJECT-21 @1h`）でも書けます。
`#21` は GitHub などでは同じリポジトリの issue / プルリクエスト #21 へのリンクになるため（`fixes #21` は GitHub の #21 を閉じます）、キーの形で書くと混ざりません。
キーは、プロジェクト識別子とそのプロジェクトの課題が一致するときだけ読み取ります（`UTF-8` のような文字は対象外）。

## 推奨設定

このテーマは、次の設定を前提に作っています（必須ではありません）。

- ステータス名: 未対応 / 処理中 / 処理済み / 完了
- ユーザー名の表示形式: 「姓 名」
- 言語: 日本語（English にすると、テーマが追加する文言も英語になります。その他の言語は英語で表示します）

## ソースからビルド

```bash
npm ci            # 初回のみ（圧縮に使う esbuild を入れます。Node.js が必要）
./src/build.sh    # 圧縮版をビルド（配布・コミットはこちら）
./src/build.sh --dev   # 非圧縮版（ファイルごとの区切りコメント付き。ローカルでのデバッグ用）
```

`src/css/*.css` と `src/js/*.js` をファイル名順に連結し、esbuild で圧縮して `themes/greenboard/` に書き出します。
`npm ci` をしていない場合は `npx` で同じ版の esbuild を取得して使います。
共通部品（`15-c-*`）は 1 か所にだけ実装し、ページごとのファイルではレイアウトだけを指定する方針です（`docs/COMPONENTS.md`）。
`src/` を直したら、ビルドした `themes/greenboard/` も一緒にコミットしてください。

ファビコン（`themes/greenboard/favicon/favicon.ico`、16・32・48px 入り）は `src/favicon/` の SVG から作ります。
SVG を直したら `node src/favicon/build.cjs` で作り直し、ico も一緒にコミットしてください（`npx playwright install chromium` 済みであること）。
Redmine はテーマの `favicon/` にあるファイルを 1 つだけ使うため、ここには `favicon.ico` だけを置きます。

## 自動チェック（CI）

プルリクエストごとに GitHub Actions（`.github/workflows/ci.yml`）で次を確かめます。

- **ビルドずれ**: `./src/build.sh` をやり直し、`themes/greenboard/` がコミットされたものと違えば失敗します（ビルド忘れや、ビルド済みファイルだけを直した場合）。
- **stylelint / eslint**: `src/css` と `src/js` の書き間違いを見つけます（`npm run lint`）。
- **表示崩れ**: Docker で Redmine を立ち上げ、架空のデータ（`tests/visual/seed.rb`）で主要な 8 画面を 375px・768px・1024px・1280px で撮り（課題一覧・課題・ボードは 375px と 1280px のダークも）、
  `tests/visual/screenshots/` の基準画像と比べます。日付は 2026-06-15 に固定しているので、日によって表示が変わることはありません。
  変化があるとジョブが失敗し、プルリクエストに変わった画面の一覧と、比較画像（基準・今回・差分）へのリンクがコメントされます。

見た目を意図して変えたときは、Actions の「CI」を **Run workflow** から、そのブランチを選んで update baselines にチェックを入れて実行すると、
新しい基準画像がブランチにコミットされ、そのコミットに対して CI と Redmine versions が自動で実行し直されます（結果はプルリクエストのチェック欄に出ます）。

手元で同じチェックをするには Docker と Node.js が必要です。

```bash
npm ci
npm run lint
tests/visual/run.sh            # 基準画像と比べる（結果は playwright-report/index.html）
tests/visual/run.sh --update   # 基準画像を作り直す
```

基準画像は CI と同じ x86_64 の Linux で作ったものです。Apple Silicon の Mac では文字の描画がわずかに違うことがあるので、
基準画像の更新は CI で行うのが確実です。

### 複数の Redmine バージョンで確かめる

```bash
./tests/redmine-versions/run.sh          # 6.0 / 6.1 / 7.0 / 開発版（master）/ 7.0 + redmine_issues_panel の開発版
```

Docker で各バージョンを順に起動し、主要画面を 1280px と 375px で開いて、JavaScript のエラーや表示できない画面がないかを確かめます。
PR では GitHub Actions でも同じ確認が動きます。詳しくは `docs/REDMINE-VERSIONS.md` を見てください。

## プラグインのテスト

`redmine_greenboard` のテストは Redmine 本体のテストの仕組みで動きます。Redmine 6 のソースの `plugins/` にこのプラグインを置き（シンボリックリンクでも構いません）、Redmine のディレクトリで実行します。

```bash
RAILS_ENV=test bin/rails db:create db:migrate redmine:plugins:migrate
bin/rails redmine:plugins:test NAME=redmine_greenboard
```

PR で `plugins/` を変更すると、GitHub Actions（`.github/workflows/plugin-tests.yml`）が Redmine 6.0 / 6.1 / 7.0 で同じテストを動かし、失敗すると PR も失敗します。

移行機能のテストは `plugins/redmine_greenboard/test/unit/migration/` にあります。各ツールのサンプル CSV（`test/fixtures/migration/`）を読み込み、取り込みの結果（「移行元キー」による二重取り込みの防止、元の日時の保持、通知メールを送らないこと）を確かめます。

## ライセンス

GNU General Public License v2.0（Redmine と同じ）。`LICENSE` を参照してください。
アイコンは Redmine 本体のアイコンスプライトを使用しています。
