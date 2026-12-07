import Foundation

/// AI エージェント向けのスキル（Claude Code などが読む SKILL.md）を組み立てる。`nanopic --skill` が出力する。
///
/// 版ごとに変わる中身（ツールの一覧と説明、下塗りの進め方）は、MCP サーバーと同じ元
/// （AgentToolbox.instructions、AgentToolSchemas.swift、AppToolSchemas.swift）から作るので、手で書き写さない。
/// 手で書くのは、CLI と MCP の使い分けと、よくある手順だけ。
public enum AgentSkill {
    /// スキルの名前（Agent Skills の決まり: 小文字・数字・ハイフンで 64 文字まで、置くフォルダーの名前と同じ）
    public static let name = "nanopic"

    /// いつ使うかの説明（Agent Skills の決まり: 1024 文字まで）
    public static let description = """
    Nanopic（macOS のペイントアプリ）の絵を読む・書き出す・描く。PSD や作品パッケージ（.npic）の中身を調べる、\
    PNG や動画に書き出す、起動中の Nanopic のキャンバスに MCP で描く・塗る・下塗りするときに使う。\
    キーワード: nanopic, npic, psd, レイヤー, 下塗り, ペイント
    """

    /// ツールの分け方（一覧の見出し）。どこにも入っていないツールは「その他」に出る（テストで見つける）
    static let groups: [(title: String, tools: [String])] = [
        ("書類とファイル（アプリ側）", ["list_documents", "new_document", "open_file", "switch_document", "close_document",
                              "save_psd", "export_psd", "export_png", "export_movie", "export_mp4", "import_image", "make_work", "pages", "set_view"]),
        ("見る", ["get_document", "get_image", "pick_color", "list_brushes"]),
        ("描く・塗る", ["stroke", "fill", "lasso_fill", "fill_selection", "draw_text", "add_text", "edit_text", "clear", "select",
                    "set_color", "edit_palette", "select_brush", "update_brush", "create_brush"]),
        ("下塗り", ["find_regions", "fill_regions", "find_gaps", "close_gaps", "fill_leftovers"]),
        ("レイヤー", ["add_layer", "update_layer", "set_active_layer", "move_layer", "duplicate_layer", "merge_down",
                  "delete_layer", "group_layers"]),
        ("画像の調整・変形", ["transform", "adjust_color", "luma_to_alpha", "crop", "resize_canvas"]),
        ("書き出し設定", ["publish_settings", "publish"]),
        ("アニメ・リグ（作品だけ）", ["timeline", "set_key", "rig", "add_deformer", "add_parameter", "set_form", "add_motion", "add_turn"]),
        ("まとめて送る・取り消す", ["batch", "undo", "redo"]),
    ]

    /// MCP のツール名 → 説明。アプリ側のツールも入れる
    static var catalog: [String: String] {
        AgentToolbox.parseSchemas(coreToolSchemas)
            .merging(AgentToolbox.parseSchemas(appToolSchemas)) { _, new in new }
            .mapValues(\.description)
    }

    /// 説明の最初の文（一覧で 1 行にする）
    /// 括弧（「（…）」）の中の「。」では切らない
    static func summary(_ description: String) -> String {
        var depth = 0
        for i in description.indices {
            switch description[i] {
            case "（", "(": depth += 1
            case "）", ")": depth = max(depth - 1, 0)
            case "。" where depth == 0: return String(description[...i])
            default: break
            }
        }
        return description
    }

    /// YAML の二重引用符の文字列にする（説明に「: 」が入るので、そのままでは YAML として読めない）
    static func yamlQuoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// SKILL.md の全文
    public static func markdown(version: String, mcpEndpoint: String = "http://127.0.0.1:47823/mcp") -> String {
        let catalog = catalog
        var listed = Set<String>()
        var toolList = ""
        for g in groups {
            let names = g.tools.filter { catalog[$0] != nil }
            guard !names.isEmpty else { continue }
            toolList += "\n### \(g.title)\n\n"
            for n in names {
                listed.insert(n)
                let work = AgentToolbox.workOnlyTools.contains(n) ? "（作品だけ）" : ""
                toolList += "- `\(n)`\(work): \(summary(catalog[n]!))\n"
            }
        }
        let rest = catalog.keys.filter { !listed.contains($0) }.sorted()
        if !rest.isEmpty {
            toolList += "\n### その他\n\n" + rest.map { "- `\($0)`: \(summary(catalog[$0]!))\n" }.joined()
        }

        return """
        ---
        name: \(name)
        description: \(yamlQuoted(description))
        metadata:
          nanopic-version: "\(version)"
          generated-by: "nanopic --skill"
        ---

        # Nanopic

        Nanopic は macOS / iPad のラスターのペイントアプリ。絵は PSD（一枚絵）か、作品パッケージ `.npic`
        （アニメ・リグ・複数ページを持つフォルダー。中身は `book.json` と `pages/<id>.psd`・`pages/<id>.json`）で保存する。

        このスキルは Nanopic \(version) の `nanopic --skill` が出力した。版が変わったら出し直す。

        ## CLI と MCP の使い分け

        | したいこと | 使うもの |
        |---|---|
        | ファイルの中身（大きさ、ページ、レイヤー、タイムライン）を調べる | CLI `nanopic info` |
        | ファイルを PNG・動画に書き出す（アプリを起動しない、何枚もまとめて） | CLI `nanopic export` |
        | ユーザーが開いているキャンバスを見る・描く・塗る・下塗りする | MCP（起動中の Nanopic） |
        | ユーザーに見せながら直す、⌘Z で取り消せるようにする | MCP |

        - CLI はファイルを読むだけで、元のファイルを書き換えない。Nanopic を起動していなくても動く。
        - MCP は起動中の Nanopic の中で動く。ユーザーが開いている書類を操作し、画面にすぐ出る。
          保存していない変更は CLI からは見えない（CLI が読むのはディスクの上のファイル）。
        - App Store 版の Nanopic は App Sandbox の中で動くので、MCP の `open_file`・`save_psd` などは
          ユーザーが Nanopic で開いた書類・保存パネルで選んだ場所のほかは読み書きできない。断られたらユーザーに開いてもらう。

        ## CLI

        ```sh
        nanopic info 作品.npic            # 大きさ・ページ・レイヤーの木・タイムライン・リグ（人が読む形）
        nanopic info --json 作品.npic     # 同じ内容を JSON で
        nanopic export 作品.npic -o out.png             # 1 ページ目を、今見えている状態で 1 枚の PNG に
        nanopic export 作品.npic --page 2 -o p2.png     # 2 ページ目
        nanopic export 作品.npic -o anim.mp4            # タイムラインを動画に（.mp4 / .mov は ProRes 4444 / .gif。作品だけ）
        nanopic export 作品.npic --format apng -o anim.png   # APNG。--format png-sequence -o フォルダー で連番
        nanopic --skill                   # このスキルを出力する
        nanopic --version
        ```

        ページの番号は 1 から。エラーは標準エラーに出て、終了コードが 0 以外になる。

        ## MCP

        Nanopic の設定 > エージェント連携で MCP サーバーを入れる（既定のポートは 47823、127.0.0.1 だけで待ち受ける）。
        Claude Code なら:

        ```sh
        claude mcp add --transport http nanopic \(mcpEndpoint)
        ```

        ### 進め方（MCP サーバーの説明と同じ）

        \(AgentToolbox.instructions)

        ### 一枚絵と作品

        一枚絵（PSD・画像・新しい書類）では、タイムライン・リグ・ページの操作は断られる。`make_work` で作品にしてから呼ぶ。
        作品の保存は `.npic` になり、元の PSD は残る。素の PSD がほしいときは `export_psd`（タイムラインとリグは入らない）。

        ## よくある手順

        - **ファイルの中身を確かめる**: `nanopic info --json 作品.npic` でページとレイヤーを見る。
          見た目は `nanopic export 作品.npic -o /tmp/preview.png` で書き出して画像を読む。
        - **線画の下塗り**: MCP で `get_document` → `find_regions`（reference: 線画のレイヤー）→ 番号ごとに色を決めて
          `fill_regions` → `fill_leftovers` → `get_image` で確かめる。
        - **作品のページを全部 PNG にする**: `nanopic info --json` でページ数を数え、`nanopic export --page N` を繰り返す。
        - **開いている絵を書き出す**: 保存していない変更も含めたいなら MCP の `export_png`、保存した状態でよいなら CLI。

        ## MCP のツール一覧

        引数の形は MCP の `tools/list` で分かる。ここは名前と最初の 1 文だけ。
        \(toolList)
        """
    }
}
