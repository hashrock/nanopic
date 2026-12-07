# 作品パッケージ（.npic）と一枚絵／作品の画面の形式的な検証

2026-12-07。対象は `research/npic-verify` ブランチの bce90c8（「一枚絵と作品で画面を分ける」まで）。

## 結論

- **WorkBook（ページの列と保存）は、調べた範囲では正しかった。** ランダムな操作列（ページの追加・複製・削除・並べ替え、描く、
  書き出し設定、タイムライン、手放す、上書き保存、別名保存、開き直し、保存の失敗）を参照モデルと突き合わせ、
  300 通り × 60 手（約 19 分）で食い違いはなかった。わざとバグを入れると見つかることも確かめた（下の「テストの効き目」）。
- **画面と保存の分岐（AppState まわり）には穴があった。** TLA+ で状態機械に書いて TLC で全部の状態をたどると、
  4 つの不変条件が破れた。原因は 3 つで、どれも直した（明らかに安全な範囲）。
  1. 「レイヤー ＞ おまかせで動かす／立体的に振り向かせる」が一枚絵でも出ていて、一枚絵に見えない動きが付く
  2. MCP の `save_psd` で、1 ページの作品を `.psd` に保存できてしまう。作品が一枚絵に戻り、リグモードのまま残る。
     1.x のサイドカー付き PSD を開いた作品なら、**元の PSD とサイドカーを上書きする**（サイドカーは消えることもある）
  3. 保存で作品になったとき（`writeWork`）、Editor のタイムラインの開閉を合わせ直していない
- 直していない穴（提案に留めたもの）: 開いている作品を Finder で動かすと別名でも保存できなくなる、
  キーのないタイムラインの設定が保存で落ちる、`book.json` の重複したページ ID、壊れたページの json が直らない、など。
  下の「直していない穴」に再現手順と案をまとめた。

## 調べ方

| 対象 | 道具 | ファイル |
|---|---|---|
| 画面の状態（書類の種類、作品か、モード、タイムライン、保存の分岐、MCP の保存） | TLA+ / TLC（全状態の探索） | `npic-model/NpicApp.tla`、`npic-model/Fixed.cfg`、`npic-model/check.sh` |
| WorkBook（ページの列、読み込み、保存の置き換え、開き直し） | Swift のプロパティベーステスト（ランダムな操作列 + 参照モデル） | `Tests/NanopicCoreTests/WorkPropertyTests.swift` |
| 実際のアプリでの再現 | 別ポートで起動した Nanopic に MCP を送る | 下の「実アプリでの確認」 |

TLC は Homebrew の `tlaplus`（2.19）を、Java は Homebrew の `openjdk`（26）をそのまま使った（PATH には入っていなかったので
`check.sh` で足している）。プロジェクトには何も足していない。

## 1. 状態と遷移

### 書類（タブ）ごとの状態

| 状態 | コードでの持ち方 | 値 |
|---|---|---|
| 作品か | `DocumentSession.book != nil`（`AppState.isWork` は今のタブのこれ） | 一枚絵 / 作品 |
| ページの列 | `WorkBook.pageIDs`（作品のときだけ） | 1 枚以上 |
| 動きがあるか | `Editor.needsWork`（タイムラインかリグが空でない） | ある / ない |
| 保存先 | `DocumentSession.fileURL`（作品なら `book.url`、なければ Editor の `fileURL`） | なし / `.psd` / `.npic` |
| 開いたもの | `AppState.load(url:)` の分岐 | 新規・画像・PSD・1.x のサイドカー付き PSD・`.npic` |
| 未保存 | 作品なら `WorkBook.isDirty`（どれかのページの Editor、またはページの構成）、ほかは `Editor.isDirty` | |
| 読み込んだページ | `WorkBook.editors`（開いたページだけ） | |

開いたときの状態（`load(url:)`）:

| 開いたもの | 作品か | 動き | 保存先 |
|---|---|---|---|
| 新規 | 一枚絵 | なし | なし |
| 画像（PNG など） | 一枚絵 | なし | なし |
| PSD（サイドカーなし、または `switchFolders`・`publish` だけ） | 一枚絵 | なし | 元の `.psd` |
| 1.x のサイドカー付き PSD（タイムライン・リグあり） | 作品（1 ページ、まだ保存していない） | あり | 元の `.psd`（ただし上書きはしない） |
| `.npic` | 作品 | ページによる | `.npic` |

### 画面全体の状態

| 状態 | コード | 値 |
|---|---|---|
| 今のタブ | `activeDocument` | |
| モード | `AppState.mode` | 描く / リグ |
| 描くモードでのタイムライン | `showsTimelineInDraw`（全タブ共通） | |
| タイムラインを出すか | `timelineOpen = isWork && (mode == .rig || showsTimelineInDraw)` | |
| Editor 側の写し | `Editor.timelineOpen`（表示を切り替えたときに自動でキーを打つかに使う） | |

### 遷移

| 操作 | 条件 | 結果 |
|---|---|---|
| タブの切り替え（`activate` → `attach`） | | 移った先が一枚絵でリグモードなら描くモードに戻す。`editor.timelineOpen` を合わせる |
| 作品にする（`makeWork`、MCP `make_work`） | 一枚絵 | 1 ページの作品。保存先は変えない（元の PSD は残す） |
| 描く／リグ（`setMode`） | リグは作品だけ | |
| タイムラインを表示 | メニューとボタンは作品だけ | |
| おまかせで動かす・振り向かせる | （修正前）どの書類でも | 動きが付き、作品ならリグモードにして再生 |
| タイムライン・リグのパネル、MCP の動きのツール | 作品だけ（MCP は `workOnlyTools` で断る） | |
| ページの追加・複製・削除・並べ替え | 作品だけ。削除は 2 枚以上 | |
| 保存（`save`） | 保存先が `.npic` → 作品として上書き。`.psd` で `mustSaveAsWork` でない → PSD に上書き。それ以外 → 保存パネル | |
| 別名で保存（`saveAs`） | 種類は `mustSaveAsWork`（作品か、動きがある）なら `.npic`、ほかは `.psd` だけ | |
| `writeWork` | | 作品でなければここで作品になる。保存先は `.npic` |
| `writePSD` | 2 ページ以上の作品は断る | （修正前）1 ページの作品は一枚絵に戻る |
| MCP `save_psd` | path の拡張子で `writeWork` か `writePSD`。PSD は動きか 2 ページ以上なら断る | （修正前）1 ページの作品は PSD に書けた |
| PSD として書き出し（`exportPSD`、MCP `export_psd`） | | 写しを書くだけ。保存先・未保存の印は変えない |

## 2. 守られるべき性質

画面と保存（TLA+ で調べたもの）:

| 名前 | 性質 | 結果（修正前） |
|---|---|---|
| `NotWorkIsDraw` | 一枚絵の書類はリグモードにならない | **破れる** |
| `EditorTimelineConsistent` | 今の書類の `Editor.timelineOpen` は `AppState.timelineOpen` と同じ（一枚絵でタイムラインが開かない） | **破れる** |
| `MotionOnlyInWork` | 動き（タイムライン・リグ）は作品にしかない | **破れる** |
| `NoWorkInPsd` | 動きか 2 ページ以上を持つ書類は `.psd` に書かれない | 守られる |
| `OriginalUntouched` | 1.x のサイドカー付き PSD（元のファイル）は書き換えられない | **破れる** |
| `NeverDemoted` | 作品から一枚絵へは戻らない | **破れる** |
| `MultiPageNotPsd` | 2 ページ以上の作品の保存先は `.psd` でない | 守られる |

作品パッケージ（Swift のテストで調べたもの）:

| 性質 | 結果 |
|---|---|
| ページは 1 枚以上。最後の 1 ページは消えない | 守られる |
| ページ ID は並べ替えで変わらず、重複しない（自分で作った作品では） | 守られる（壊れた `book.json` は下の W3） |
| 未保存の印は「最後の保存・開き直しから何か変えたか」と一致する | 守られる |
| 保存して開き直すと、ページの順・各ページの中身・動き（タイムラインのキー）・書き出し設定が戻る | 守られる（キーのないタイムラインの設定は下の W1） |
| 読み込んでいないページ・変えていないページは、上書き保存でも別名保存でも失われない | 守られる（元の作品が動いたときは下の W2） |
| 消したページのファイルは、保存した作品に残らない | 守られる |
| 保存に失敗したら、保存先のファイルも WorkBook の状態（列・保存先・未保存の印）も変わらない | 守られる |
| 複製したページを触っても、元のページは変わらない | 守られる |

## 3. モデルと検査

### TLA+（`npic-model/NpicApp.tla`）

書類 2 つ（タブ 2 つ）、ページは最大 2 枚。絵の中身は持たず、上の表の状態だけを持つ。開いたもの 5 種類の組み合わせを全部初期状態にし、
操作（タブの切り替え、作品にする、モード、タイムライン表示、描く、おまかせで動かす、動きの編集、ページの追加・削除、
保存、別名で保存、MCP の `save_psd` を path なし・`.psd`・`.npic` で）をすべての順でたどる。
保存パネルは「キャンセル」「新しい場所」「（PSD なら）元のファイルを置き換え」のどれも選べるものとした。

`Fixed = TRUE` で、この調査で入れた修正を入れたときの動きになる。

```
docs/research/npic-model/check.sh
```

結果（修正前のモデルは不変条件ごとに、修正後はまとめて）:

```
[破れる]   NotWorkIsDraw
  Initial: タブ 1 = 新規、タブ 2 = .npic（1 ページ、動きなし）、今のタブ = 2
  SetMode: mode="rig"
  McpSavePsd: book=<<FALSE, FALSE>>, demoted=TRUE, ext=<<"none", "psd">>
[破れる]   EditorTimelineConsistent      （上と同じ反例。Editor.timelineOpen が true のまま残る）
[破れる]   MotionOnlyInWork
  Initial: タブ 1 = 新規
  AddMotionMenu: motion=<<TRUE, FALSE>>
[守られる] NoWorkInPsd (347118 distinct states found)
[破れる]   OriginalUntouched
  Initial: タブ 2 = 1.x のサイドカー付き PSD（作品として開く）
  EditMotion: motion=<<FALSE, FALSE>>       （タイムライン・リグを全部消す）
  McpSavePsd: book=<<FALSE, FALSE>>, demoted=TRUE, origTouched=TRUE   （path なし = 元の PSD）
[破れる]   NeverDemoted
  McpSavePsd: book=<<FALSE, FALSE>>, demoted=TRUE
[守られる] MultiPageNotPsd (347118 distinct states found)

--- 修正後（Fixed = TRUE）
Model checking completed. No error has been found.
1269328 states generated, 88400 distinct states found, 0 states left on queue.
The depth of the complete state graph search is 11.
```

途中、修正案（1 と 2）だけを入れたモデルでも `EditorTimelineConsistent` が破れた
（新規の書類で「タイムラインを表示」を入れたまま、MCP `save_psd` に `.npic` の path を渡す → 保存で作品になるが Editor の
`timelineOpen` は false のまま）。これが 3 つ目の修正になった。

### Swift のプロパティベーステスト（`WorkPropertyTests.testRandomOperations`）

参照モデルは「ページの ID の列と、ページごとの（目印のレイヤー名の列、書き出しの品質、タイムラインの fps）、未保存の印」。
決まった種の乱数で操作を選び、毎手のあとに WorkBook と参照モデルを比べる。保存のたびに、保存先を新しい WorkBook で開いて
全ページを読み、参照モデルと比べる（読み込んでいないページの取りこぼしもここで分かる）。

保存の失敗は、元の作品の `pages/` を一時的に空にして作る（読み込んでいないページのコピーが失敗する）。失敗したら、
保存先のファイルの中身を前後で全部比べる。コピーが要らない（全ページが新しいか変わっている）ときは成功するので、成功として扱う。

- 既定は 8 通り × 30 手（約 9 秒）。`NPIC_PROP_RUNS`・`NPIC_PROP_STEPS` で増やせる。
- 300 通り × 60 手でも食い違いはなかった（`NPIC_PROP_RUNS=300 NPIC_PROP_STEPS=60`）。

#### テストの効き目

わざと Work.swift を壊して、見つかるかを確かめた（確かめたあと元に戻した）。

| 入れたバグ | 結果 |
|---|---|
| 変えていないページの `<id>.json` をコピーしない | 見つかる（開き直すと fps・書き出し設定が消える） |
| ページを動かしても `structureChanged` を立てない | 見つかる（未保存の印の食い違い） |

## 4. 見つかったもの

### 直したもの

#### B1. 一枚絵に「おまかせで動かす」「立体的に振り向かせる」で見えない動きが付く

再現（修正前）:
1. 新しい書類（または素の PSD）を開き、何か描く
2. レイヤー ＞ おまかせで動かす ＞ どれか
3. 「動きを付けました」と出るが、一枚絵なのでリグモードにならず、タイムラインも出ない（`setMode(.rig)` が断られる）。再生だけ始まる
4. ⌘S を押すと、`mustSaveAsWork`（動きがある）で `.npic` の保存パネルが出る。PSD の書類のはずが作品として保存される

MCP の `add_motion`・`add_turn` は一枚絵では断るので、メニューとだけ食い違っていた。

直し方: メニューの 2 つを、ほかの動きの UI（動画を書き出し、タイムラインを表示）と同じく作品でだけ出す。
`AppState.addMotion`・`addTurn` も一枚絵では何もしない（`NanopicApp.swift`、`WorkMode.swift`）。

#### B2. MCP の `save_psd` で作品が一枚絵に戻る（元の 1.x の PSD を上書きすることもある）

再現（修正前）:
1. `.npic`（1 ページ、動きなし）を開く。または一枚絵で `make_work` する
2. リグモードにする（⌥⌘T）
3. MCP: `save_psd` に `path: ".../a.psd"` を渡す
4. 保存でき、`pages` の `is_work` が false になる。画面はリグモードのまま（モードの切り替えは一枚絵なので出ない）。
   `Editor.timelineOpen` も true のまま残る

1.x のサイドカー付き PSD のとき（修正前）:
1. タイムラインかリグのあるサイドカー付き `作品.psd` を開く（作品として開く）
2. タイムラインのトラックとリグを全部消す（`needsWork` が false になる）
3. MCP: `save_psd` を path なしで呼ぶ → 保存先は元の `作品.psd` なので、そこに上書きし、`Sidecar.write` で `作品.nanopic` も書き直す
   （中身が空になれば消す）。設計の「元の PSD とサイドカーには触らない」が破れる

画面の ⌘S・別名で保存は `mustSaveAsWork`（作品なら必ず `.npic`）で守られていて、MCP の `save_psd` だけが
`needsWork` と「2 ページ以上」しか見ていなかった。`writePSD` も「1 ページだけの作品なら、素の PSD の書類に戻る」作りだった。

直し方: `writePSD` は作品を断る（作品から一枚絵へは戻さない。素の PSD がほしければ「PSD として書き出し」）。
MCP の `save_psd` も作品なら断り、`.npic` の path か `export_psd` を案内する（`AppState.swift`、`AgentIntegration.swift`）。

#### B3. 保存で作品になったとき、Editor のタイムラインの開閉が合わない

再現（修正前。B1 を直したあとでも MCP からは起きる）:
1. 作品を開いて「タイムラインを表示」を入れる（`showsTimelineInDraw` はタブ共通）
2. 新しい書類のタブに移る（一枚絵なのでタイムラインは出ない）
3. MCP: `save_psd` に `path: ".../b.npic"` を渡す → 作品になり、タイムラインが出る
4. 出ているのに `Editor.timelineOpen` は false のままで、表示の切り替えで自動のキーが打たれない（タブを切り替えるまで）

直し方: `writeWork` で作品にしたときも、`makeWork` と同じく `editor.timelineOpen = timelineOpen` を入れる。

### 直していない穴（提案）

再現は `WorkPropertyTests` に `XCTExpectFailure` 付きのテストとして入れた（直せばテストが「思った失敗が起きなかった」で知らせる）。

#### W1. キーのないタイムラインの設定（fps・長さ・ループ）は保存で落ちる

`testTimelineSettingsWithoutKeysSurviveSave`。`Editor.prepareForSave` が `timeline.isEmpty`（トラックがない）なら nil にし、
`PageInfo.isEmpty` もそれを見るため。fps 24・96 コマにしてからキーを打たずに保存すると、開き直すと 12・24 に戻る。1.x のサイドカーでも同じ。

案: 設定が既定と違えば保存する（`Timeline.isEmpty` を「キーがない」と「既定のまま」に分ける）。ただし `needsWork` は
キーの有無のままにする（設定だけで作品扱いにしない）。

#### W2. 開いている作品を Finder で動かす・消すと、別名でも保存できない

`testSaveAsAfterSourceMovedKeepsUnloadedPages`。読み込んでいないページは保存のたびに `book.url` からコピーするので、
元の作品が動くとコピーが失敗し、**別名で保存も含めて保存全体が失敗する**。描いたページを救う手段がない
（閉じるときに「保存しない」しか選べない）。iCloud Drive の同期で置き換わったときも同じことが起きうる（推測）。

案（どれか、または組み合わせ）:
- `NSFilePresenter` で動き・名前の変更を追い、`book.url` を付け替える（NSDocument がしていること）
- 開いたときに、パッケージを読み取り専用で開いたままにする（ファイル記述子や `NSFileWrapper` で中身を持つ）
- 保存が「読み込んでいないページのコピー」で失敗したら、それを伝え、読み込めるページだけでも別名で保存できるようにする

#### W3. `book.json` に同じページ ID が 2 度あると、開けるが保存できない

`testDuplicatePageIDInManifest`。手で直したり、ほかのツールが書いたりした `book.json` でしか起きないが、
開けてしまうので、あとで保存が「同じ名前の項目がすでに存在する」で失敗し続ける。

案: 開くときに重複を除く（または壊れた作品として断る）。あわせて、2 ページ目以降の PSD がない作品も、
開くときに見つけて知らせるとよい（今は、そのページを開くときと、保存のコピーで失敗する）。

#### W4. 読めなかったページの動き（json）は、そのページを変えないと直らない

`testBrokenPageInfoIsRewritten`。`WorkBook.editor(_:)` のコメントは「次に保存するとき書き直す」だが、
保存は「変えていないページは前のファイルをコピー」なので、壊れた json がそのまま残る。開くたびに動きが空に見える。

案: 読めなかったページに印を付けて、次の保存で書き直す（そのとき動きは空になるので、知らせる）。
または、壊れた json は消さずに `<id>.json.broken` に退避する。

#### W5. リグモードの作品から一枚絵のタブに移ると、道具がリグの道具のままになる

コードを読んで見つけたもの（画面では確かめていない）。`attach` は先に `setMode(.draw)`（`toolBeforeRig` の道具に戻す）を呼び、
そのあと `adoptToolState(from: old)` で前のタブの道具（リグモードの矩形選択など）を上書きする。
リグモードに入る前のブラシに戻らず、矩形選択のまま描くモードになる。

案: `attach` の中で、`adoptToolState` のあとに描くモードへの切り替え（道具を戻す）をする。または、モードを落とすときは
`toolBeforeRig` を引き継ぎ後に当てる。

#### W6. 設計メモとの食い違い（作業の残り）

- `thumbs/<id>.png` はまだ書いていない（ページパネルと Finder の表紙用。進め方の 3 と一緒に）。
- 2.0 でも素の PSD の保存でサイドカーを書いている（`switchFolders` と `publish`）。設計は「2.0 で `switchFolders` を書くのをやめる」
  「素の PSD の書き出し設定はアプリの設定へ」。今の動きは 1.x との行き来には優しいが、App Sandbox ではサイドカーが書けず、
  書き出し設定だけが保存されない場面が残る（推測。`Sidecar.write` は関連ファイルとして書けないとき、空なら黙って諦め、
  中身があれば throw する）。
- `writePSD` は PSD を書いてからサイドカーを書く。サイドカーで失敗すると、PSD は新しいのに保存は失敗と出る（書き直せば揃う）。

## 5. 実アプリでの確認

`.build` とは別の場所にビルドした Nanopic を `-mcp.enabled YES -mcp.port 47937` で起動し（ユーザーの 47823 や、
ほかの調査が使うかもしれない 47910 を避けた）、`lsof` で自分の PID が待ち受けているのを確かめてから MCP を送った。
終わったら自分の PID だけを終了した。

修正前（bce90c8）:

```
> new_document            OK  新しいタブに作りました（64×64）
> make_work               OK  作品にしました。…
> save_psd a.npic         OK  保存しました: …/a.npic
> pages                   OK  {"current_page":1,"is_work":true,"page_count":1,"unsaved_changes":false}
> save_psd b.psd          OK  保存しました: …/b.psd
> pages                   OK  {"current_page":1,"is_work":false,"page_count":1,"unsaved_changes":false}   ← 作品が一枚絵に戻った
> add_motion              ERR 一枚絵の書類ではタイムラインとリグは使えません。…
```

修正後:

```
> save_psd b.psd          ERR 作品は PSD に保存できません。作品（.npic）の path を指定するか、export_psd で PSD の写しを書き出してください
> pages                   OK  {"current_page":1,"is_work":true,…}
一枚絵を save_psd plain.psd → OK、path なしでもう一度 → OK（一枚絵の PSD 保存は今までどおり）
一枚絵を save_psd promoted.npic → OK、is_work: true（保存で作品になる）
作品で export_psd copy.psd → OK（写しは書ける）
```

画面だけで起きること（B1 のメニュー、B2 のリグモードが残ること、W5）は、画面を操作できる道具がなかったので、実アプリでは見ていない。
コードと TLA+ のモデルで示した。B2 の「1.x の元の PSD を上書きする」も、MCP にタイムライン・リグを消すツールがないため、
画面（タイムラインのトラックとリグを消す）を通さないと作れず、実アプリでは試していない。

## 6. 入れた変更

| ファイル | 変更 |
|---|---|
| `Sources/Nanopic/NanopicApp.swift` | 「おまかせで動かす」「立体的に振り向かせる」を作品でだけ出す（B1） |
| `Sources/Nanopic/WorkMode.swift` | `addMotion`・`addTurn` は一枚絵では何もしない（B1） |
| `Sources/Nanopic/AppState.swift` | `writePSD` は作品を断る（一枚絵に戻す処理を消した）（B2）。`writeWork` で作品になったら `editor.timelineOpen` を合わせる（B3） |
| `Sources/Nanopic/Agent/AgentIntegration.swift`、`AppToolSchemas.swift` | `save_psd` は作品を断り、`.npic` か `export_psd` を案内する（B2） |
| `Resources/Localizable.xcstrings` | `writePSD` の新しいエラーの文言と英訳（古い「ページが複数ある作品は…」を置き換え） |
| `Tests/NanopicCoreTests/WorkPropertyTests.swift` | ランダムな操作列のテストと、W1〜W4 の `XCTExpectFailure` 付きテスト |
| `docs/research/npic-model/` | TLA+ のモデルと検査のスクリプト |

画面の動きが変わるのは、一枚絵でメニューの 2 項目が出なくなることと、MCP の `save_psd` が作品を断ることだけ。
⌘S・別名で保存・PSD として書き出しの動きは変わらない（もともと作品を `.psd` に保存する道はなかった）。

## 補足: テストのモデルの誤り

150 通り × 60 手で一度だけ食い違いが出たが、テスト側の参照モデルの誤りだった。同じ書き出し設定をもう一度入れたとき、
`Editor.setPublishSettings` は（正しく）変更として扱わないのに、参照モデルは未保存にしていた。参照モデルを
「値が変わったときだけ未保存」に直した（タイムラインの fps も同じ）。
