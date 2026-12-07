# 文字を PSD のテキストレイヤーとして保存できるか（調査）

調べた日: 2026-12-07。ブランチ `research/psd-text`。

## 結論

- **できる。ただし「Photoshop が開いたときに描き直してくれる前提のデータ」になる。**
  テキストレイヤーの箱（`TySh`）の並びは公開仕様にあるが、文字の中身を持つ EngineData の書式は公開されていない。
  ほかのアプリ（CLIP STUDIO、Krita、ag-psd など）も、推測で組み立てたデータを書き、描き直しは Photoshop に任せている。
- **画素（Nanopic で描いた文字の絵）は必ず一緒に書く。** GIMP は画素だけを使うので、画素がないと文字が消える（手元で確認）。
  CLIP STUDIO の「画像とテキスト」書き出しと同じ考え方。
- **縦書きは危うい。** 縦書きの印を書くこと自体はできる（`Ornt = Vrtc`、`WritingDirection 2`、`Procession 1`）。
  一方で問題が 2 つある。
  - ag-psd は「縦書きで書くと Photoshop が落ちることがある」と明記している。
  - Pixelmator Pro は縦書きのテキストレイヤーを**横書きに描き直してしまう**（手元で確認）。画素を一緒に入れても見た目が崩れる。
- 進め方の提案:
  1. Nanopic の中に「文字レイヤー」を作る。
  2. PSD には画素だけを書き、文字の情報は Nanopic 独自のブロックに書く。
  3. 横書きだけ `TySh` を足す。
  4. 縦書きは、Photoshop の実機で確かめられるまで独自ブロックだけにする。

## 1. 公開仕様でどこまで分かるか

Adobe Photoshop File Format Specification（https://www.adobe.com/devnet-apps/photoshop/fileformatashtml/ ）の
「Additional Layer Information」に、次のブロックが載っている。

### `TySh`（Type tool object setting、Photoshop 6.0 以降）

| 長さ | 中身 |
|---|---|
| 2 | 版（1） |
| 6×8 | 変形の行列 xx, xy, yx, yy, tx, ty（double） |
| 2 | テキストの版（50） |
| 4 | 記述子の版（16） |
| 可変 | テキストの記述子（Descriptor。クラス `TxLr`） |
| 2 | ワープの版（1） |
| 4 | 記述子の版（16） |
| 可変 | ワープの記述子 |
| 16 | left, top, right, bottom |

- 末尾の 4 つの値は、仕様では「4 * 8」と書かれている。実装は 4 バイト × 4 として扱っている。
  - psd-tools は int32 で読む（`read_fmt("4i")`）。
  - ag-psd は float32 で読み書きする。

  手元で ag-psd が書いたファイルも 16 バイトだった。仕様の誤記と見てよい（推測）。
- テキストの記述子が持つ主な項目（ag-psd の実装と、手元のファイルから）:
  - `Txt `: 文字列（改行は `\r`）
  - `Ornt`: enum `Ornt`。`Hrzn`（横）か `Vrtc`（縦）
  - `AntA`: アンチエイリアス
  - `textGridding`、`TextIndex`、`bounds`、`boundingBox`
  - `EngineData`: 型 `tdta`（生のバイト列）。仕様の説明は「Value」の一言だけ

### `tySh`（Photoshop 5.0/5.5 の古い形）

- フォント・スタイル・文字列・色を、ばらばらの欄で持つ古い構造。今のアプリは読み飛ばすか、読むだけ。
- 書く必要はない。

### `Txt2`（CS3 以降、書類全体の文字エンジンのデータ）

- 仕様には「Raw bytes for text engine」とだけある。
- 書類全体のブロック（Layer and Mask の後ろの、レイヤーに付かない追加情報）。
- 縦書きの詳しい情報（行の向き `/LineOrientation` など）は、こちらにも入っている。
  キーが数字になっていて、まだ誰も解読しきれていない（ag-psd issue #188、Krita）。

### EngineData（仕様に書かれていない部分）

- 中身は PostScript / PDF に似た辞書。
  - `<< /EngineDict << /Editor << /Text (...) >> ... >> /ResourceDict << ... >> /DocumentResources << ... >> >>`
  - 文字列は UTF-16BE で、先頭に BOM（FE FF）が付く。
- 各実装は Photoshop が書いたファイルを見て、キーの意味を推測している。
- 手元で ag-psd に書かせると、1 レイヤーで約 7.9 KB、キーは 120 種類あった。
  - 文字ごとの書式: `StyleRun` と `RunLengthArray`
  - 段落の書式: `ParagraphRun`
  - 字形の並び: `Rendered`
  - フォントの一覧: `FontSet`
  - 禁則の文字の組: `KinsokuSet`
  - 文字組み（約物どうしの間隔の決まり）: `MojiKumiSet`
- フォントは PostScript 名で指す（例: `HiraginoSans-W3`）。

## 2. 既存の実装

| 実装 | 読む | 書く（Photoshop で編集できる文字） | 縦書き | 出典 |
|---|---|---|---|---|
| ag-psd（TypeScript） | ○ | ○。画素は作らない | 書けるが「壊れることがある」と明記 | https://github.com/Agamnentzar/ag-psd 、issue #188 #55 |
| psd-tools（Python） | ○（`TypeLayer.text`、`engine_dict`、`typesetting`） | 読んだものを書き戻すだけ。新しく作る・変える API はない | 読める（`writing_direction`） | https://pypi.org/project/psd-tools/ |
| psd.js / PSD.rb | ○ | × | 読むだけ | https://github.com/meltingice/psd.js 、https://github.com/layervault/psd.rb |
| PhotoshopAPI（C++/Python） | ○ | ○ | `set_orientation(Vertical)` あり | https://github.com/EmilDohne/PhotoshopAPI |
| Aspose.PSD（商用） | ○ | ○ | 23.10 から縦書き | https://reference.aspose.com/psd/net/aspose.psd.fileformats.psd/textorientation |
| Krita 5.3 / 6.0 | ○（SVG テキストへ変換） | 限られた範囲で○。`Txt2` を書くと PSD が開けなくなるので書かない | 一部保存する | https://krita.org/en/release-notes/krita-5-3-release-notes/ 、https://invent.kde.org/graphics/krita/-/merge_requests/1954 |
| GIMP 3.2 | 画素として読む（手元で確認） | × | – | 開発版 3.3.2 で編集可能な文字として読む予告: https://www.gimp.org/news/2026/08/16/dev-update-august-2026/ |
| Photopea | ○ | ○ | 未確認 | https://www.photopea.com/learn/text |
| CLIP STUDIO PAINT 1.12 以降 | 画素になる | 「複製を保存」で ○（下に記す） | 未確認 | https://tips.clip-studio.com/en-us/articles/6549 、https://support.clip-studio.com/en-us/faq/articles/20220034 |
| Affinity Photo 2 | 設定で文字のまま読める | ×（書き出しでラスタライズ） | 未確認 | https://affinity.help/photo2/en-US.lproj/pages/GetStarted/importAdobe.html |
| Pixelmator Pro | ○（手元で確認。下に記す） | 未確認 | **横書きに描き直す**（手元で確認） | – |

- CLIP STUDIO の「複製を保存」でのテキストの扱いは、次の 3 つから選ぶ。
  - 画像のみ
  - テキストのみ
  - 画像とテキスト: 画素のレイヤーと、その下に隠したテキストレイヤーの両方を書く

  残るのはフォント・大きさ・色だけで、フチや太字は画像になる。
  Photoshop で初めて開くと「更新」を求められる。

- ag-psd の README の注意書き:
  - 「Writing text layer with "vertical" orientation may result in broken PSD file」
  - 縦書きは「Photoshop が開くときに落ちることがある」
  - レイヤーの画素は自分では作らない
  - Photoshop で開くと、テキストレイヤーの更新を求める確認が出る。「Update」を選べば Photoshop が描き直し、「No」を選ぶと壊れた状態で残る

### 手元で確かめたこと（ag-psd 34.2.4、psd-tools 1.27.0、GIMP 3.2.4、Pixelmator Pro）

スクラッチのフォルダーで、ag-psd を使って 400×400 の PSD を作った。中身は、白の背景、横書き「こんにちは」、縦書き「縦書きです」のテキストレイヤー。

- 構造:
  - `TySh` は 1 レイヤーあたり 8,532 バイト。
  - 行列は `[1,0,0,1,tx,ty]`、テキストの版は 50、記述子の版は 16。
  - EngineData は `tdta` で 7,904 バイト。
- 横と縦の EngineData の違いは、次の 3 か所だけだった。
  - `Rendered/Shapes/WritingDirection`: 0 → 2
  - `Children[0]/Procession`: 0 → 1
  - `Lines/WritingDirection`: 0 → 2

  ほかに、記述子の `Ornt` が `Hrzn` から `Vrtc` に変わる。
  縦中横・文字の向き（`BaselineDirection`）・`Txt2` は、ag-psd は書かない。
  `Rendered/Shapes/.../Lines/Children` は空のまま（字形の並びは Photoshop に作らせる）。
- psd-tools: 2 枚とも `type` のレイヤーとして読め、`writing_direction` は 0 と 2 になった。
  合成（`composite()`）は文字を描き直さず、レイヤーの画素を使った。
- GIMP 3.2.4（`gimp-console` から読み込み）:
  - テキストレイヤーは普通の画素のレイヤー（`is_text_layer` が False）になった。
  - 画素を入れたファイルは正しく見えた。
  - **画素を入れていないファイルは文字が消えて白紙になった。**
- Pixelmator Pro（AppleScript で開いて PNG に書き出し）:
  - 2 枚とも `text layer` として読み、文字列も取れた。
  - 画素の有無に関係なく、**画素を使わず自分で描き直した**（2 つの書き出しはバイト単位で同じだった）。
  - **縦書きは横書きとして描かれ、右にはみ出した。**
  - 位置は `tx, ty` を 1 行目のベースラインとして扱っていた。
- Affinity は Canva へのログイン画面で止まり、確かめられなかった。CLIP STUDIO も操作を自動化できないので、確かめていない。

## 3. 縦書きと日本語の組版を表す要素

| 要素 | どこに書くか | 対応状況 |
|---|---|---|
| 縦書き | 記述子 `Ornt = Vrtc`。EngineData `WritingDirection 2`、`Procession 1`。`Txt2` の `/LineOrientation 2` | ag-psd・PhotoshopAPI・Aspose・Krita が書く。Photoshop で落ちることがある（ag-psd）。`Txt2` は誰も確実には書けていない |
| 文字の向き（欧文を回す／立てる） | StyleSheetData の `BaselineDirection`。Krita の解釈では 1 = 正立、2 = 回転、3 = 縦中横 | ag-psd は既定値 2 を書くだけ。Krita は読む |
| 縦中横 | `BaselineDirection 3` の文字の並び（run）。位置の調整は `TCYUpDownAdjustment` / `TCYLeftRightAdjustment`。段落の `AutoTCY` | Photoshop にある（アジア言語用テキストオプション）。書ける公開実装は見つからない |
| ルビ | **Photoshop にはルビの機能がない**（Adobe Community、2019）。`/Ruby` は OpenType のルビ用字形のフラグで、ルビの組版ではない | PSD でルビを表す方法はない。親文字とルビを別のテキストレイヤーにするしかない |
| 禁則 | 段落の `Kinsoku`（KinsokuSet の名前を指す）と `KinsokuOrder`。資源の `KinsokuSet`（`PhotoshopKinsokuHard` / `Soft`） | ag-psd は既定の組を書く |
| 文字組み・ぶら下がり・詰め | `MojiKumiTable`、`Burasagari`、`Tsume` | ag-psd は既定値を書く |

出典:

- Krita の変換コード: https://github.com/KDE/krita/blob/master/libs/psdutils/cos/psd_text_data_converter.cpp
- 縦中横: https://helpx.adobe.com/photoshop-elements/using/asian-type.html
- ルビ: https://community.adobe.com/t5/photoshop-ecosystem-bugs/p-copy-and-paste-japanese-kanji-with-ruby-above-it-only-pastes-the-ruby-and-none-of-the-kanji/idi-p/12663600

Photoshop がこの 2019 年以降にルビへ対応したかは未確認。

## 4. 画素を一緒に持つ必要があるか

ある。理由は 4 つ。

- Photoshop 以外では、テキストレイヤーの扱いが 3 通りに分かれる。
  - 画素だけを使う: GIMP 3.2、macOS の ImageIO・クイックルック（合成画像）、psd-tools の合成、CLIP STUDIO（読むとラスタになる）
  - 文字の情報から描き直す: Pixelmator Pro。Krita と Affinity（設定次第）もたぶん同じ（推測）
  - 編集できる文字として読む: Photopea、Krita
- Photoshop も、開いたときは画素を表示している。「更新」を選んで初めて、自分のエンジンで描き直す。
  「No」を選ぶと、画素のまま編集できない状態で残る。
- Photoshop が出す確認の文言は「Some text layers might need to be updated before they can be used for vector based output」。
  - `Txt2` がない・合わないことが、他アプリ製のファイルで確認が出るきっかけらしい（ag-psd の実装からの推測）。
  - フォントがないと、先にフォントを置き換える確認が出る（ag-psd #55）。
- Nanopic は合成画像（merged）も書いているので、サムネイルとクイックルックは今までどおり正しい。

見た目が崩れない作り方:

1. テキストレイヤーにも、Nanopic で描いた画素を必ず入れる（いま文字ツールで描いているのと同じマスク）。
2. 合成画像も今までどおり書く。
3. `Txt2` は書かない（Krita も ag-psd の `invalidateTextLayers` も同じ判断）。Photoshop は開くときに更新を求めるので、「更新」すれば描き直される。
4. 文字を描き直すアプリ（Pixelmator Pro）では、フォント・字間・行送りの差で、見た目が少しずれることは避けられない。
   縦書きは大きく崩れる。このため、縦書きのレイヤーには `TySh` を付けない選択肢を残す（下の段階 3）。
5. 文字の元の情報は Nanopic 独自のブロックにも書く（`nSwt` と同じやり方）。
   EngineData を読み直さなくても、Nanopic では元どおり編集できるようにする。
   ほかのアプリで保存し直すとブロックは消えるが、画素は残る。

## 5. Nanopic で作るなら

### 今のコード

- `Sources/NanopicCore/Text.swift`:
  - `TextSettings`: フォントのファミリー名、大きさ（px）、アンチエイリアス
  - `TextRasterizer.mask`: CoreText で 1 行ずつ横に描いて、塗る量のマスクを作る
  - `Editor.drawText`: マスクを編集レイヤーに塗る（取り消しは 1 回分）
- 文字は確定した時点で画素になり、あとから直せない。
- 文字の入力は 3 か所にある。
  - Mac: `Sources/Nanopic/TextTool.swift` の `TextEntryController`（`NSTextField`、1 行）
  - iPad: `iPad/Nanopic/PadCanvasView.swift`
  - MCP: `Sources/NanopicAgent/AgentTools.swift` の `drawText`
- `Sources/NanopicCore/PSD.swift`:
  - `LayerKind` は `raster` と `folder` だけ。
  - 追加情報のブロックは `luni`・`lsct`・`lspf`・`lyid`・`nSwt` を書く。
  - 読むときは知らないキー（`TySh` も）を読み飛ばし、画素だけを使う。
  - このため、**今でも Photoshop 製の PSD を開いて保存すると、テキストレイヤーは画素のレイヤーになる**（文字の情報は消える）。
- 解像度は `doc.dpi` を書く（既定 72）。

### 段階

1. **文字レイヤー（Nanopic の中だけ）**
   - `LayerKind` に `text` を足す（または raster に文字の情報を添える）。
   - 持たせる情報:
     - 文字列
     - フォント（ファミリー名と PostScript 名）
     - 大きさ
     - 色
     - アンチエイリアス
     - 位置（1 行目の基準点）
     - 向き（横／縦）
     - 行送り
   - 画素はいつも、その情報から作り直したキャッシュとして持つ。
   - 文字ツールでテキストレイヤーをクリックしたら、編集に戻る。
   - ブラシなどで描こうとしたら「ラスタライズしますか」と聞いてから画素のレイヤーにする（Photoshop と同じ）。
   - 移動・拡大縮小は、まず移動だけにする（行列は持っておく）。
2. **PSD に画素と独自ブロックを書く・読む**
   - 画素はいつもどおり書く。
   - 文字の情報は独自キー（例: `nTxt`、中身は版番号つきの JSON）に書く。
   - 読むときに `nTxt` があれば文字レイヤーに戻す。
   - ほかのアプリでは普通の画素のレイヤーに見えるので、壊れる心配がない。
   - ここまでで「Nanopic の中では文字を後から直せる」が手に入る。
3. **横書きに `TySh` を足す**
   - ag-psd の `encodeEngineData` を手本に、EngineData を最小限の固定のひな形で作る。
   - ひな形に差し込むのは次のものだけ。
     - 文字列
     - フォントの PostScript 名
     - 大きさ
     - 色
     - 揃え
     - 行送り
   - `Txt2` は書かない。
   - 縦書きは、この段階では `TySh` を付けず、`nTxt` と画素だけにする。
   - 読み込み側の確認先: Pixelmator Pro（描き直しの位置ずれ）、GIMP・CLIP STUDIO（画素で正しく見えるか）、Photopea（編集できるか）。
4. **Photoshop の実機で確かめてから、縦書きに `TySh` を足す**
   - `Ornt Vrtc`、`WritingDirection 2`、`Procession 1` を書く。
   - Photoshop の持ち主に、次のことを確かめてもらう。
     - 落ちないか
     - 「更新」で正しく縦に組まれるか
   - Pixelmator Pro では横書きに化けるので、設定（「縦書きも Photoshop の文字として書く」）にするかを決める。
5. **Photoshop 製の文字を読む**（必要なら）
   - `TySh` を読み、横書き・1 書式の簡単なものだけを文字レイヤーにする。
   - それ以外は、画素のレイヤーに `TySh` の生のバイト列を添えて持ち、**中身を変えていなければ保存のときにそのまま書き戻す**。
     Photoshop 製の文字が、Nanopic を通すと消える問題がなくなる。
   - 画素に手を入れたら、`TySh` は捨てる。
6. **縦中横・文字の向き**
   - 縦書きの中の数字・欧文を、run ごとの `BaselineDirection`（3 = 縦中横、Krita の解釈）で表す。
   - Nanopic 側は CoreText の縦書き（`kCTVerticalFormsAttributeName`、`kCTRubyAnnotationAttributeName` など）で描く。
   - ルビは PSD に表す方法がないので、Nanopic の中だけの機能にする。
     PSD には画素で書き、`TySh` は親文字だけにするか付けない。

### 危うい点

- **EngineData は推測の書式。** Photoshop の版が上がると、受け付け方が変わるかもしれない。
  ひな形は固定にし、Photoshop で確かめた組み合わせだけを書く。
  確かめられない機能（縦書き・縦中横）は、`TySh` を書かずに画素で逃がす。
- **Photoshop を持っていない。** 手元のアプリでは「開ける」「壊れない」までしか確かめられない。
  特に縦書きが Photoshop で落ちないかは、Photoshop で開くまで分からない（Photopea での確認は参考にとどまる）。
- **フォント名。**
  - `TextSettings` の既定は「システムのフォント」で、PostScript 名は `.SFNS-…` のような内部の名前になる。
    ほかのアプリでは見つからず、フォントの置き換えになる。
  - 文字レイヤーでは実在のフォントを選ばせるか、書き出すときに代わりの名前（ヒラギノなど）を入れる。
  - iPad と Mac でフォントが違う点にも注意する。
- **大きさの単位。**
  - Nanopic は px。PSD の文字の大きさは pt で見せる。
  - EngineData の `FontSize` と変形の行列が、`doc.dpi` とどう関係するかは未確認（72 dpi なら同じになるはず。推測）。
  - 72 dpi 以外の書類で、Photoshop の実機で確かめる。
- **位置の基準。**
  - Pixelmator Pro は `tx, ty` を 1 行目のベースラインとして描いた。
  - Nanopic は今、1 行目の左上を基準にしている。ベースラインに直して書く必要がある。
  - 縦書きの基準点（1 行目の上端・中心線と思われる。推測）は、別に決める。
- **描き直すアプリとの差。** Pixelmator Pro などは自分で描き直すので、字間・行送り・カーニングの差でずれる。避けられないので、ずれる前提で文書に書く。
- **複数行と書式の混在。**
  - 今の入力は 1 行の `NSTextField`。
  - 複数行や部分ごとの色を入れると、`StyleRun` と `ParagraphRun` の長さの計算を誤りやすい（改行は `\r`、UTF-16 の単位で数える）。
  - 最初は 1 書式に限る。
- **ほかのアプリで保存し直すと消える。** `nTxt` も `TySh` も、CLIP STUDIO で保存し直すと消える（`nSwt` と同じ）。画素は残るので、見た目は崩れない。
- **取り消しと保存の大きさ。**
  - 文字レイヤーの編集は、文字の情報の変更として取り消せるようにする（画素はキャッシュ）。
  - `TySh` は 1 レイヤーで約 8 KB と小さいので、ファイルの大きさは問題にならない。

## 手で確かめること（残り）

- CLIP STUDIO・Affinity で、`TySh` と画素つきの PSD を開いたときの見え方（今回は自動で確かめられなかった）。
- Photopea で、ag-psd 製の縦書きのレイヤーを開いて編集できるか。
- Photoshop を持っている人に、横書き・縦書きのファイルを開いてもらう（落ちないか、更新の確認、更新後の見た目）。

確かめに使ったスクリプトは、スクラッチのフォルダー（`/private/tmp/claude-501/s/221894581473/scratchpad/`）にある。
プロジェクトには足していない。消える場所なので、必要なら作り直す。

- `agpsd/make.mjs`: ag-psd で PSD を作る
- `tools/dump.py`: `TySh` の構造を出す
- `tools/gimp_probe.py`: GIMP で読む
