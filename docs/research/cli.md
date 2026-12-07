# CLI 化と `nanopic --skill` の検討

調べた日: 2026-12-07。ブランチ `research/cli`。

## 結論

- **ヘッドレス CLI は作れる。** NanopicCore と NanopicAgent は AppKit を使っていない（Foundation・CoreGraphics・ImageIO・AVFoundation だけ）。
  `Editor`・`WorkBook`・`PSD`・`MovieExport`・`AgentToolbox` は、アプリを起動しなくてもそのまま動く。試作で確かめた。
- 形は **(c) 両方**を勧める。ただし順番は、ヘッドレス（ファイルを読んで書き出す）を先にし、起動中のアプリを操作するクライアントは後にする。
  エージェントはもう MCP で直接アプリを操作できるので、クライアントの CLI で増える価値は小さい。
- 配るのは **直接配布版（Developer ID）と Homebrew だけ**にする。App Store 版には CLI を入れない（App Sandbox の中の実行ファイルはターミナルから渡したパスを読めない見込み。下に書く）。
  App Store 版の利用者には、アプリの設定画面から「スキルを書き出す」を出せばよい（スキルを作る処理は NanopicAgent に置いたので、アプリからも呼べる）。
- `nanopic --skill` は、**MCP サーバーと同じ元から作る**（`AgentToolbox.instructions`、`AgentToolSchemas.swift`、`AppToolSchemas.swift`）。
  手で書くのは CLI と MCP の使い分けと、よくある手順だけ。ツールを足したのに一覧に入れ忘れると、テストが落ちる。
- 試作: `nanopic-cli info`・`export`・`--skill`・`--version` を実行ターゲットとして足した。`swift test` は全部通る（216 件、もとからの skip 1 件）。

## 1. 今の作り（調べたこと）

| 部分 | 置き場 | アプリなしで動くか |
|---|---|---|
| PSD の読み書き、合成、描画、作品（`WorkBook`）、動画の書き出し | NanopicCore | 動く |
| MCP のツールの大半（描く、塗る、下塗り、レイヤー、タイムライン、リグ、publish） | NanopicAgent の `AgentToolbox` | 動く。`AgentToolbox(editor:)` に Editor を 1 つ渡すだけ |
| 書類（タブ）、開く・保存、ページの切り替え、`export_png`・`export_movie`・`set_view` | アプリの `AgentIntegration.swift`（`AppState` の拡張） | 動かない（`AppState`・保存パネル・キャンバスの表示に頼る） |
| MCP サーバー（HTTP、JSON-RPC） | アプリの `MCPServer.swift`（Network.framework） | 作りは AppKit に頼らないが、アプリの中にある |

- アプリ側のツールも、中身はほとんど Core の呼び出し（`PSD.write`、`MovieExport.export`、`editor.flattenedImage()`、`WorkBook.write`）。
  アプリに残る必要があるのは、「どの書類を操作するか」と、保存パネル・App Sandbox の扱いだけ。
- ブラシの保存（`update_brush`・`create_brush` で変えたブラシをユーザーの設定に残す）はアプリ側の仕事。
  CLI の Editor は既定のブラシしか持たず、ユーザーのブラシは使えない。CLI で描くツールを出すなら、ここは割り切るか、設定を読む道を作る。

## 2. CLI の形

### (a) ヘッドレス（Core だけでファイルを処理する）

できること:
- ファイルの中身を調べる（大きさ、ページ、レイヤーの木、タイムライン、リグ）
- PNG・動画（MP4・ProRes・GIF・APNG・PNG の連番）・PSD への書き出し、PSD ↔ `.npic` の変換
- `AgentToolbox` のツールを、ファイルに対して順に当てて別のファイルに保存する（下の「`nanopic run`」）。たとえば下塗りをバッチで回す
- CI やスクリプトの中で、何枚もまとめて処理する

できないこと:
- ユーザーが開いている書類（保存していない変更）を見る・変える
- 画面で見せる、⌘Z で取り消させる
- ユーザーのブラシや設定を使う（上に書いた）

### (b) 起動中のアプリを操作するクライアント（MCP を叩く）

`nanopic mcp tools`、`nanopic mcp call stroke '{"points": …}'` のように、ローカルの MCP サーバー（127.0.0.1）に JSON-RPC を送るだけのもの。

- できること: MCP でできることを、シェルやスクリプトから呼べる。`open_file` で開かせる、`export_png` で保存していない状態を書き出す、など。
- できないこと: アプリが起動していない・MCP を入れていないと動かない。ポートを知る必要がある（設定の `mcp.port`。既定 47823）。
- エージェントにとっては、MCP を直接使えば済む。シェルからしか呼べない場面（スクリプト、Makefile、MCP に対応していない道具）のためのもの。
- MCP サーバーには認証がない（127.0.0.1 だけで待ち受け、ブラウザーの Origin を断っている）。クライアントを作っても、この前提は変わらない。

### (c) 両方

1 つの実行ファイルに、ファイルを処理するコマンドと `nanopic mcp …` を同居させる。勧めるのはこれ。順番は (a) が先。

### 配り方

| 経路 | やり方 | 注意 |
|---|---|---|
| アプリに同梱（直接配布版） | `Nanopic.app/Contents/Helpers/nanopic` に入れ、`release.sh` の codesign で一緒に署名・公証する。メニューか設定に「コマンドラインツールを入れる」を置き、`/usr/local/bin/nanopic` などにシンボリックリンクを張る（または手順を表示する） | `Contents/MacOS/` には置かない。大文字小文字を区別しない APFS では `Nanopic` と `nanopic` が同じ名前になる。同じ理由で、SwiftPM のプロダクト名は試作では `nanopic-cli` にした |
| Homebrew | cask の `binary` で、アプリの中の実行ファイルを `$(brew --prefix)/bin` にリンクする。例: `binary "#{appdir}/Nanopic.app/Contents/Helpers/nanopic"`（出典: https://docs.brew.sh/Cask-Cookbook 。同じページの例は `binary "#{appdir}/Atom.app/Contents/Resources/app/apm/bin/apm"`） | cask は今の配布用 zip（`dist/Nanopic-<版>.zip`）を指せばよい。tap を自分で持つか、公式の cask に出すかは別に決める |
| Homebrew（ソースから） | formula で `swift build -c release --product nanopic-cli` | リポジトリを公開していなければ使えない（公開しているかは確かめていない） |
| App Store 版 | 入れない | 下に書く |

App Store 版について:
- App Store Review Guidelines 2.4.5 は、Mac のアプリに「適切に sandbox されている」こと（i）、「共有の場所にコードやリソースを入れない」こと（ii）を求める
  （出典: https://developer.apple.com/app-store/review/guidelines/ 。原文 "cannot install code or resources in shared locations"）。
  つまり `/usr/local/bin` にリンクを張る操作は、App Store 版ではできない。バンドルの中に実行ファイルを置くこと自体は禁じていない。
- バンドルの中の実行ファイルも sandbox を付けて署名する必要がある。Apple の「Embedding a command-line tool in a sandboxed app」
  （https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app ）は JavaScript がないと本文が読めず、今回は確かめられなかった。
  **推測**: sandbox の付いた CLI をターミナルから起動しても、引数で渡したパスはユーザーが選んだファイルにならないので読めない。ヘッドレス CLI としては役に立たない。
- 代わりに、App Store 版の利用者が CLI を使いたいときは、直接配布版か Homebrew の CLI を別に入れてもらう。
  CLI は sandbox の外で動くので、ファイルは普通に読める。(b) のクライアントも、App Store 版のアプリの MCP にそのままつながる
  （ただしアプリ側のファイルのツールは、今までどおり sandbox の制約を受ける）。
- iPad 版には CLI もシェルもないので関係しない。iPad で作った `.npic`・PSD を Mac の CLI で読むのは問題ない（同じ形式）。

## 3. コマンドの設計案

`○` は試作で動いたもの。

| コマンド | すること | 対応する MCP のツール | 共通にできる所 |
|---|---|---|---|
| `info [--json] <file>` ○ | 大きさ、ページ、レイヤーの木、タイムライン、リグ | `get_document`、`pages`、`timeline`、`rig` | レイヤーの木は `get_document` の結果をそのまま使った（`AgentToolbox.call`） |
| `export <file> -o out.png [--page N]` ○ | 今見えている状態を 1 枚の PNG に | `export_png` | `editor.flattenedImage()`。アプリ側のツールと同じ |
| `export <file> -o out.mp4\|.mov\|.gif` ○、`--format apng\|png-sequence` ○ | タイムラインを動画・連番に | `export_movie` | `MovieExport.export` と `editor.movieOptions()`（アプリの書き出し設定と同じ範囲・大きさ） |
| `export --all-pages -o dir/` | 全ページを連番の PNG に | なし（docs/npic.md の「PDF・連番の書き出し」） | Core に「作品をまとめて書き出す」を作り、アプリのメニューと CLI で共有する |
| `render <file> [--frame N] [--region x,y,w,h] [--scale s] [--set 口=あ]` | コマ・範囲・スイッチを指定して描く | `get_image`（region・scale）、`set_key`、`rig` の values | `getImage` の切り抜き・縮小を公開関数にする |
| `publish <file> [--page N] [-o 先]` | ページの書き出し設定（`pages/<id>.json` の publish）どおりに書き出す | `publish` | `editor.publish(to:settings:)` がそのまま使える。書き出し先は PSD からの相対パスで解ける。bookmark は使わない |
| `convert a.psd b.npic` / `convert a.npic --page N b.psd` | PSD ↔ 作品 | `make_work` + `save_psd`、`export_psd` | `WorkBook(editor:).write(to:)`、`PSD.write` |
| `thumbs <file.npic>` | 表紙・サムネイル | なし | docs/npic.md の `thumbs/<id>.png` を作る処理ができたら共有 |
| `run <file> script.json -o out.npic` | ツールの列（`batch` と同じ形）をファイルに当てて保存 | 全部（`AgentToolbox`） | `AgentToolbox.call("batch", …)` をそのまま使える。`get_image` の PNG はファイルに書くか捨てる |
| `mcp tools` / `mcp call <tool> <json>` | 起動中のアプリに送る | 全部 | クライアントは 100 行ほど（URLSession で POST するだけ）。ポートは `--port` か `defaults read com.hashrock.nanopic mcp.port` |
| `--skill` ○、`--version` ○ | スキルを出す、版を出す | `initialize` の instructions | `AgentSkill`（NanopicAgent） |

約束:
- 元のファイルは書き換えない（`run` と `convert` も出力先を別に取る。上書きは `--in-place` を明示したときだけ、にするかは後で決める）。
- ページは 1 から数える（MCP の `pages` と同じ）。
- 結果は標準出力、エラーは標準エラーに出し、失敗は終了コード 1。`--json` で機械向けの形。
- エージェント向けの文は、MCP と同じく訳さない（README の方針）。

### AgentToolbox を CLI から呼べるか

呼べる。試作の `info` は `AgentToolbox(editor:).call("get_document", [:])` を使っている。もう少し進めるなら:

1. **アプリ側のツールを「書類の持ち主」に分ける。** `AgentIntegration.swift` のツールのうち、書類を選ぶ所（`list_documents`・`switch_document`・`open_file`・`close_document`・`new_document`・`set_view`）だけをアプリに残し、
   書き出し（`export_png`・`export_psd`・`export_movie`）とページ（`pages`）と保存は、NanopicAgent に `AgentHost` のような小さい protocol を置いて、
   「今の Editor」「今の WorkBook」「ファイルの読み書きの前後の処理（sandbox の言い換え）」をもらう形にする。
   アプリは `AppState` で、CLI は 1 ファイルを持つだけの `HeadlessHost` で満たす。
2. ツールの説明（`AppToolSchemas.swift`）は試作で NanopicAgent に移した（`public let appToolSchemas`）。アプリの動きは変わらない。
3. CLI で出さないツールを決める: `update_brush`・`create_brush`（保存先がない）、`undo`・`redo`（1 回の実行の中では使えるが意味が薄い）、`set_view`。

## 4. `nanopic --skill`

### Claude Code のスキルの決まり（公式ドキュメントで確かめたこと）

- 置き場所: 個人は `~/.claude/skills/<名前>/SKILL.md`、プロジェクトは `.claude/skills/<名前>/SKILL.md`、プラグインは `<plugin>/skills/<名前>/SKILL.md`（https://code.claude.com/docs/en/skills ）。
- Claude Code のスキルは Agent Skills という公開の決まりに沿う。決まりでは `name`（小文字・数字・ハイフン、64 文字まで、フォルダーの名前と同じ）と
  `description`（1024 文字まで、何をするかといつ使うか）が必須で、ほかは `license`・`compatibility`・`metadata`（文字列 → 文字列）・`allowed-tools`（https://agentskills.io/specification ）。
- Claude Code には独自の項目（`when_to_use`、`argument-hint`、`disable-model-invocation`、`allowed-tools` など）もあるが、
  claude.ai へのアップロードや Skills API はこの 6 つ以外の項目を断る、とある（https://code.claude.com/docs/en/skills 。この部分はページの要約から読んだので、細部は確かめきれていない）。
  なので出力は 6 つの項目だけにした。
- `SKILL.md` は 500 行までに収め、長い参考資料は別のファイルに分けるよう勧めている（両方のページ）。試作の出力は 187 行。
- Claude Code では本文の `` !`コマンド` `` が読み込みの前に実行され、出力で置き換わる（https://code.claude.com/docs/en/skills ）。Agent Skills の決まりにはない、Claude Code だけの機能。

### 出す内容

試作の `AgentSkill.markdown(version:)`（`Sources/NanopicAgent/AgentSkill.swift`）:

```
---
name: nanopic
description: "Nanopic（macOS のペイントアプリ）の絵を読む・書き出す・描く。…キーワード: nanopic, npic, psd, …"
metadata:
  nanopic-version: "1.4.0"
  generated-by: "nanopic --skill"
---
# Nanopic           ← PSD と .npic の説明
## CLI と MCP の使い分け  ← 表（調べる・書き出す → CLI、開いている絵を描く・見せる → MCP）、sandbox の注意
## CLI              ← コマンドの例
## MCP              ← claude mcp add の 1 行と、AgentToolbox.instructions（下塗りの進め方）をそのまま
## よくある手順
## MCP のツール一覧   ← 見出しごとに、名前と説明の最初の 1 文（AgentToolSchemas / AppToolSchemas から）
```

- `description` に「: 」が入るので、YAML の二重引用符で包む（そのままでは YAML として読めない）。
- ツールの引数の形は入れない。MCP の `tools/list` で分かるし、入れると 500 行を超える。

### 版ごとに変わる中身を保つ

- **生成する。** ツールの一覧と説明、下塗りの進め方は、MCP サーバーが返すものと同じ文字列から作る。ツールの説明を直せば、MCP とスキルの両方が変わる。
- **テストで見張る**（`Tests/NanopicCoreTests/AgentSkillTests.swift`）: ツールを足して見出しに入れ忘れる・消したツールの名前が残る・frontmatter が決まりを外れる・500 行を超える、のどれでも落ちる。
- **版を書いておく。** `metadata.nanopic-version` に版を入れる。古いスキルが残っていても、エージェントが `nanopic --version` と見比べられる。
- 入れ方は 3 つ考えた:
  1. `nanopic --skill > ~/.claude/skills/nanopic/SKILL.md`（試作はこれ。フォルダーは先に作る）
  2. `nanopic skill install [--project]`: フォルダーを作って書く。版が同じなら何もしない。次に作るならこれ
  3. 薄い SKILL.md に `` !`nanopic --skill --body` `` だけを書き、読むたびに今の版の本文を入れる。版のずれは起きないが、Claude Code でしか効かない・
     CLI が入っていないと読み込みごと失敗する・管理者が止められる（`disableSkillShellExecution`）。勧めない
- アプリの設定画面（エージェント連携）に「スキルを書き出す…」を置けば、CLI のない App Store 版でも同じものを配れる。CLI の節は「CLI が入っていれば」と書き分ける。
- 英語版: 今の説明はすべて日本語（MCP の文は訳さない方針）。英語の利用者のエージェントでも読めはするが、`description` の言葉が合わないと呼ばれにくい。
  `description` にだけ英語の言葉を足すのが手軽（推測。呼ばれやすさは確かめていない）。

## 5. 段階的な進め方

1. **済み（試作）**: ヘッドレスの `info`・`export`（PNG、動画、連番）・`--skill`・`--version`。`AppToolSchemas` を NanopicAgent に移す。スキルのテスト。
2. **CLI を名乗れる形にする**: `convert`、`publish`、`export --all-pages`、`skill install`。引数の読み方を整える（swift-argument-parser を入れるかは、依存を増やさない方針なら手書きのままでよい）。
   今の `info` のテキスト表示と JSON の形を決めて固める（JSON はエージェントが頼るので、版が変わっても壊さない）。
3. **配る**: `build-app.sh` で `Contents/Helpers/nanopic` に入れ、`release.sh` で一緒に署名する。設定に「コマンドラインツールを入れる」。Homebrew の cask。
   App Store 用のビルド（`NANOPIC_APPSTORE=1`）には入れない（`check-appstore-app.sh` で入っていないことを確かめる）。
4. **アプリ側のツールを分ける**: `AgentHost` を作り、書き出し・ページ・保存のツールを NanopicAgent に移す。CLI とアプリで同じツールが同じ答えを返すようになる。
5. **`run`（ヘッドレスでツールを当てる）**: 下塗りなどをファイルに対してまとめて回す。
6. **`mcp` クライアント**: 要る場面が出てきたら。

最初の一歩としては 1 で十分小さく、そのまま 2 に続けられる。

## 6. 試作

変えたもの:
- `Package.swift`: 実行ターゲット `NanopicCLI`（プロダクト名 `nanopic-cli`）。依存は NanopicCore と NanopicAgent だけ。
- `Sources/NanopicCLI/main.swift`: `info`・`export`・`--skill`・`--version`。版はアプリに同梱したとき `.app` の Info.plist から読み、なければ `dev`。
- `Sources/NanopicAgent/AgentSkill.swift`: SKILL.md を組み立てる。
- `Sources/Nanopic/Agent/AppToolSchemas.swift` → `Sources/NanopicAgent/AppToolSchemas.swift`（`public` にしただけ。中身は同じ）。
  `scripts/check-localization.py` の古いパスを消した（NanopicAgent は訳の検査の対象外なので、移しても検査は変わらない）。
- `Tests/NanopicCoreTests/AgentSkillTests.swift`

確かめたこと（2 ページで 1 ページ目にタイムラインとスイッチのある作品と、素の PSD を作って試した）:

```
$ swift build --product nanopic-cli
$ .build/debug/nanopic-cli info sample.npic
sample.npic（作品、2 ページ）
ページ 1: 200 × 120、タイムライン 12 コマ 12 fps
  ▸ 口（スイッチ）
    - あ（非表示）
    - 閉じ
  - 線画
  - レイヤー 1
  - 用紙
ページ 2: 64 × 48
  - レイヤー 1
  - 用紙
$ .build/debug/nanopic-cli export sample.npic --page 2 -o p2.png      → 64 × 48 の PNG
$ .build/debug/nanopic-cli export sample.npic -o anim.mp4             → 12 コマ（.gif、--format png-sequence も同じく書けた）
$ .build/debug/nanopic-cli export plain.psd -o x.mp4                  → 「タイムラインがないので動画にできません」、終了コード 1
$ .build/debug/nanopic-cli --skill > SKILL.md                         → 187 行。frontmatter は YAML として読める
$ swift test                                                          → 216 件、失敗 0（skip 1 はもとから）
$ swift build                                                         → アプリも含めて通る
```

気づいたこと:
- `Sidecar.read` は App Sandbox 向けに `NSFileCoordinator`（関連ファイル）を通るので、サイドカーがないと標準エラーに
  `NSFileSandboxingRequestRelatedItemExtension: Failed to issue extension …` と出る。CLI ではファイルがあるときだけ読むようにした。
  Core 側で「ないなら黙って nil」にしてもよい。
- 確かめていないこと: Claude Code が出力したスキルを実際に読み込んで使うか（frontmatter は決まりに合わせ、YAML として読めることだけ確かめた）。
  アプリを起動しての確認はしていない（アプリのコードは、ツールの説明の置き場を移しただけ）。
