------------------------------ MODULE NpicApp ------------------------------
(***************************************************************************)
(* Nanopic 2.0 の「一枚絵と作品」の画面と保存の状態機械（docs/npic.md）。    *)
(* AppState.swift・Documents.swift・Pages.swift・WorkMode.swift・           *)
(* Agent/AgentIntegration.swift の分岐を、書類 2 つ（タブ 2 つ）で写したもの。 *)
(*                                                                         *)
(* 絵の中身は持たず、書類ごとに次だけを持つ。                                *)
(*   book    作品か（DocumentSession.book != nil）                          *)
(*   pages   ページ数（作品のときだけ意味がある）                            *)
(*   motion  動きを持つか（Editor.needsWork: タイムラインかリグがある）       *)
(*   ext     保存先の拡張子（"none" はまだ保存先がない）                     *)
(*   origin  開いたもの（新規・画像・PSD・1.x のサイドカー付き PSD・.npic）   *)
(* 画面全体では、今のタブ・モード（描く／リグ）・描くモードのタイムライン表示。 *)
(*                                                                         *)
(* Fixed = TRUE で、この調査で入れた修正（または提案）を入れたときの動きにする。*)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Docs, MaxPages, Fixed

Origins == {"new", "image", "psd", "psd1x", "npic"}

VARIABLES
    book, pages, motion, dirty, ext, origin,
    active, mode, showTL,
    edTL,          \* Editor.timelineOpen（書類ごとに持つ写し）
    badPsd,        \* 履歴: 動きか 2 ページ以上を持つ書類を .psd に書いた
    origTouched,   \* 履歴: 1.x のサイドカー付き PSD（元のファイル）に書いた
    demoted        \* 履歴: 作品が一枚絵に戻った

vars == <<book, pages, motion, dirty, ext, origin, active, mode, showTL, edTL, badPsd, origTouched, demoted>>

isWork == book[active]
\* AppState.timelineOpen
TimelineOpen(d, m, s) == book[d] /\ (m = "rig" \/ s)
\* AppState.mustSaveAsWork
MustSaveAsWork(d) == book[d] \/ motion[d]

-----------------------------------------------------------------------------
\* 開いたときの状態（AppState.load(url:)）
InitDoc(o) ==
    CASE o = "new"   -> [book |-> FALSE, pages |-> 1, motion |-> FALSE, ext |-> "none"]
      [] o = "image" -> [book |-> FALSE, pages |-> 1, motion |-> FALSE, ext |-> "none"]
      [] o = "psd"   -> [book |-> FALSE, pages |-> 1, motion |-> FALSE, ext |-> "psd"]
      \* サイドカーにタイムライン・リグがあれば作品として開く。保存先はまだ元の PSD
      [] o = "psd1x" -> [book |-> TRUE,  pages |-> 1, motion |-> TRUE,  ext |-> "psd"]
      [] o = "npic"  -> [book |-> TRUE,  pages |-> 1, motion |-> FALSE, ext |-> "npic"]

Init ==
    /\ origin \in [Docs -> Origins]
    /\ book   = [d \in Docs |-> InitDoc(origin[d]).book]
    /\ ext    = [d \in Docs |-> InitDoc(origin[d]).ext]
    \* .npic は 1〜MaxPages ページで、動きがあってもなくてもよい
    /\ pages  \in {p \in [Docs -> 1..MaxPages] : \A d \in Docs : origin[d] # "npic" => p[d] = 1}
    /\ motion \in {m \in [Docs -> BOOLEAN] : \A d \in Docs :
                     origin[d] # "npic" => m[d] = InitDoc(origin[d]).motion}
    /\ dirty = [d \in Docs |-> FALSE]
    /\ active \in Docs
    /\ mode = "draw"
    /\ showTL = FALSE
    /\ edTL = [d \in Docs |-> FALSE]
    /\ badPsd = FALSE
    /\ origTouched = FALSE
    /\ demoted = FALSE

-----------------------------------------------------------------------------
\* 保存の効果（a は今の書類）

\* AppState.writePSD(to:)。2 ページ以上の作品は throw（何も変わらない）
WritePSD(a, samePath) ==
    IF book[a] /\ pages[a] > 1 THEN UNCHANGED vars
    ELSE
      /\ badPsd' = (badPsd \/ motion[a])
      /\ origTouched' = (origTouched \/ (samePath /\ origin[a] = "psd1x"))
      /\ demoted' = (demoted \/ book[a])
      /\ book' = [book EXCEPT ![a] = FALSE]
      /\ ext' = [ext EXCEPT ![a] = "psd"]
      /\ dirty' = [dirty EXCEPT ![a] = FALSE]
      /\ UNCHANGED <<pages, motion, origin, active, mode, showTL, edTL>>

\* AppState.writeWork(to:)。作品でなければここで作品になる。
\* 修正前は Editor.timelineOpen を合わせ直さない（makeWork は合わせる）
WriteWork(a) ==
    /\ book' = [book EXCEPT ![a] = TRUE]
    /\ ext' = [ext EXCEPT ![a] = "npic"]
    /\ dirty' = [dirty EXCEPT ![a] = FALSE]
    /\ edTL' = IF Fixed THEN [edTL EXCEPT ![a] = (mode = "rig" \/ showTL)] ELSE edTL
    /\ UNCHANGED <<pages, motion, origin, active, mode, showTL, badPsd, origTouched, demoted>>

\* 保存パネル（AppState.saveAs）。種類は mustSaveAsWork で決まり、パネルはその拡張子しか選ばせない。
\* PSD のときは、元のファイルを選んで置き換えることもできる。キャンセルもできる
SavePanel(a) ==
    \/ UNCHANGED vars
    \/ MustSaveAsWork(a) /\ WriteWork(a)
    \/ ~MustSaveAsWork(a) /\ WritePSD(a, FALSE)
    \/ ~MustSaveAsWork(a) /\ ext[a] = "psd" /\ WritePSD(a, TRUE)

-----------------------------------------------------------------------------
\* 操作

\* タブを切り替える（activate → attach）
Activate(d) ==
    /\ d # active
    /\ LET m == IF ~book[d] /\ mode = "rig" THEN "draw" ELSE mode IN
         /\ active' = d
         /\ mode' = m
         /\ edTL' = [edTL EXCEPT ![d] = TimelineOpen(d, m, showTL)]
    /\ UNCHANGED <<book, pages, motion, dirty, ext, origin, showTL, badPsd, origTouched, demoted>>

\* ファイル > 作品にする
MakeWork ==
    /\ ~isWork
    /\ book' = [book EXCEPT ![active] = TRUE]
    /\ pages' = [pages EXCEPT ![active] = 1]
    /\ edTL' = [edTL EXCEPT ![active] = (mode = "rig" \/ showTL)]
    /\ UNCHANGED <<motion, dirty, ext, origin, active, mode, showTL, badPsd, origTouched, demoted>>

\* 描く｜リグ の切り替え（setMode）。リグは作品でだけ
SetMode(m) ==
    /\ m # mode
    /\ m = "draw" \/ isWork
    /\ mode' = m
    /\ edTL' = [edTL EXCEPT ![active] = TimelineOpen(active, m, showTL)]
    /\ UNCHANGED <<book, pages, motion, dirty, ext, origin, active, showTL, badPsd, origTouched, demoted>>

\* 表示 > タイムラインを表示（作品でだけ出す）
ToggleTimeline ==
    /\ isWork
    /\ showTL' = ~showTL
    /\ edTL' = [edTL EXCEPT ![active] = TimelineOpen(active, mode, ~showTL)]
    /\ UNCHANGED <<book, pages, motion, dirty, ext, origin, active, mode, badPsd, origTouched, demoted>>

Draw ==
    /\ dirty' = [dirty EXCEPT ![active] = TRUE]
    /\ UNCHANGED <<book, pages, motion, ext, origin, active, mode, showTL, edTL, badPsd, origTouched, demoted>>

\* レイヤー > おまかせで動かす／立体的に振り向かせる（メニュー。修正前は一枚絵でも出ていた）。
\* Editor.addMotion で動きが付き、setMode(.rig) は一枚絵では断られる
AddMotionMenu ==
    /\ Fixed => isWork
    /\ motion' = [motion EXCEPT ![active] = TRUE]
    /\ dirty' = [dirty EXCEPT ![active] = TRUE]
    /\ mode' = IF isWork THEN "rig" ELSE mode
    /\ edTL' = [edTL EXCEPT ![active] = TimelineOpen(active, IF isWork THEN "rig" ELSE mode, showTL)]
    /\ UNCHANGED <<book, pages, ext, origin, active, showTL, badPsd, origTouched, demoted>>

\* タイムライン・リグのパネルや MCP（作品でだけ使える）で、動きを付ける・全部消す
EditMotion ==
    /\ isWork
    /\ motion' = [motion EXCEPT ![active] = ~@]
    /\ dirty' = [dirty EXCEPT ![active] = TRUE]
    /\ UNCHANGED <<book, pages, ext, origin, active, mode, showTL, edTL, badPsd, origTouched, demoted>>

AddPage ==
    /\ isWork /\ pages[active] < MaxPages
    /\ pages' = [pages EXCEPT ![active] = @ + 1]
    /\ dirty' = [dirty EXCEPT ![active] = TRUE]
    /\ UNCHANGED <<book, motion, ext, origin, active, mode, showTL, edTL, badPsd, origTouched, demoted>>

DeletePage ==
    /\ isWork /\ pages[active] > 1
    /\ pages' = [pages EXCEPT ![active] = @ - 1]
    /\ dirty' = [dirty EXCEPT ![active] = TRUE]
    /\ UNCHANGED <<book, motion, ext, origin, active, mode, showTL, edTL, badPsd, origTouched, demoted>>

\* ファイル > 保存（AppState.save）
Save ==
    LET a == active IN
    IF ext[a] = "npic" THEN WriteWork(a)
    ELSE IF ext[a] = "psd" /\ ~MustSaveAsWork(a) THEN WritePSD(a, TRUE)
    ELSE SavePanel(a)

\* ファイル > 別名で保存
SaveAs == SavePanel(active)

\* MCP の save_psd（path なし・既存の PSD・新しい PSD・新しい .npic）
McpSavePsd(path) ==
    LET a == active
        url == IF path = "none" THEN (IF ext[a] \in {"psd", "npic"} THEN ext[a] ELSE "err") ELSE path
        same == (path = "none")
        refuse == motion[a] \/ (book[a] /\ pages[a] > 1) \/ (Fixed /\ book[a])
    IN
    CASE url = "npic" -> WriteWork(a)
      [] url = "psd"  -> IF refuse THEN UNCHANGED vars ELSE WritePSD(a, same)
      [] OTHER        -> UNCHANGED vars

Next ==
    \/ \E d \in Docs : Activate(d)
    \/ MakeWork
    \/ \E m \in {"draw", "rig"} : SetMode(m)
    \/ ToggleTimeline
    \/ Draw
    \/ AddMotionMenu
    \/ EditMotion
    \/ AddPage
    \/ DeletePage
    \/ Save
    \/ SaveAs
    \/ \E p \in {"none", "psd", "npic"} : McpSavePsd(p)

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
\* 不変条件

TypeOK ==
    /\ book \in [Docs -> BOOLEAN]
    /\ pages \in [Docs -> 1..MaxPages]
    /\ mode \in {"draw", "rig"}

\* 一枚絵の書類はリグモードにならない
NotWorkIsDraw == ~isWork => mode = "draw"

\* 今の書類の Editor.timelineOpen は AppState.timelineOpen と一致する（一枚絵ではタイムラインが開かない）
EditorTimelineConsistent == edTL[active] = TimelineOpen(active, mode, showTL)

\* 動き（タイムライン・リグ）は作品にしかない（一枚絵の画面に、見えない動きがない）
MotionOnlyInWork == \A d \in Docs : motion[d] => book[d]

\* 動きか 2 ページ以上を持つ書類は .psd に書かれない
NoWorkInPsd == ~badPsd

\* 1.x のサイドカー付き PSD（元のファイル）は書き換えられない
OriginalUntouched == ~origTouched

\* 作品から一枚絵へは戻らない
NeverDemoted == ~demoted

\* 2 ページ以上の作品の保存先は .psd ではない
MultiPageNotPsd == \A d \in Docs : (book[d] /\ pages[d] > 1 /\ ~dirty[d] /\ ext[d] # "none") => ext[d] = "npic"
=============================================================================
