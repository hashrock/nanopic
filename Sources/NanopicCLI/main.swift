import Foundation
import NanopicAgent
import NanopicCore

// nanopic: アプリを起動せずに PSD・作品（.npic）を読む CLI（試作。docs/research/cli.md）
//
//   nanopic info [--json] <ファイル>
//   nanopic export <ファイル> [--page N] [--format png|mp4|prores|apng|gif|png-sequence] -o <出力>
//   nanopic --skill
//   nanopic --version
//
// 元のファイルは書き換えない。AppKit を使わないので、ターミナルからも、アプリの中に同梱しても同じに動く。

struct CLIError: Error, CustomStringConvertible {
    var description: String
    init(_ s: String) { description = s }
}

let usage = """
使い方:
  nanopic info [--json] <ファイル.psd|.npic>
  nanopic export <ファイル> [--page N] [--format 形式] -o <出力>
      形式: png（既定。.png）/ mp4 / prores（.mov）/ apng / gif / png-sequence（出力はフォルダー）
      png 以外はタイムラインを動画にする（作品だけ）
  nanopic --skill      AI エージェント向けのスキル（SKILL.md）を出力する
  nanopic --version
"""

/// 版。アプリに同梱したときは .app の Info.plist から読む（Contents/MacOS か Contents/Helpers に置く想定）
var version: String {
    var url = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    for _ in 0..<3 {
        url.deleteLastPathComponent()
        if let d = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")),
           let v = d["CFBundleShortVersionString"] as? String { return v }
    }
    return "dev"
}

// MARK: - 開く

/// 開いた書類。PSD は 1 ページ、作品はページの列
struct Opened {
    var url: URL
    var kind: String
    var pageIDs: [UUID?]
    var editor: (Int) throws -> Editor
}

func open(_ path: String) throws -> Opened {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError("ファイルがありません: \(path)") }
    switch url.pathExtension.lowercased() {
    case Work.pathExtension:
        let book = try WorkBook(contentsOf: url)
        return Opened(url: url, kind: "work", pageIDs: book.pageIDs) { try book.editor(book.pageIDs[$0]) }
    case "psd", "psb":
        let e = Editor(width: 1, height: 1)
        let doc = try PSD.read(Data(contentsOf: url))
        // 1.x のサイドカー（作品.nanopic）があればタイムライン・リグも読む（アプリと同じ）
        // （Sidecar.read は App Sandbox 向けに関連ファイルの仕組みを通り、ないときも標準エラーに書くので、あるときだけ読む）
        let fm = FileManager.default
        let hasSidecar = fm.fileExists(atPath: Sidecar.url(for: url).path) || fm.fileExists(atPath: Sidecar.legacyURL(for: url).path)
        let sidecar = hasSidecar ? ((try? Sidecar.read(for: url)) ?? nil) : nil
        e.load(doc, url: url, sidecar: sidecar ?? Sidecar())
        return Opened(url: url, kind: e.needsWork ? "psd+sidecar" : "psd", pageIDs: [nil]) { _ in e }
    default:
        throw CLIError("読めない種類のファイルです（.psd か .npic）: \(path)")
    }
}

func page(_ o: Opened, _ n: Int) throws -> Editor {
    guard (1...o.pageIDs.count).contains(n) else { throw CLIError("--page は 1〜\(o.pageIDs.count) で指定してください") }
    return try o.editor(n - 1)
}

// MARK: - info

/// 1 ページの中身。レイヤーの木は MCP の get_document と同じもの（AgentToolbox をそのまま使う）
func pageInfo(_ e: Editor, id: UUID?) throws -> [String: Any] {
    let toolbox = AgentToolbox(editor: e)
    guard case let .text(text)? = try toolbox.call("get_document", [:]).first,
          let doc = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw CLIError("読めませんでした") }
    var o: [String: Any] = ["width": doc["width"]!, "height": doc["height"]!, "layers": doc["layers"]!]
    if let id { o["id"] = id.uuidString }
    let t = e.timeline
    if !t.isEmpty { o["timeline"] = ["fps": t.fps, "frame_count": t.frameCount, "tracks": t.tracks.count] }
    let r = e.rig
    if !r.isEmpty { o["rig"] = ["deformers": r.deformers.count, "parameters": r.parameters.map(\.id)] }
    return o
}

func info(_ args: [String]) throws {
    var json = false
    var path: String?
    for a in args {
        if a == "--json" { json = true } else if path == nil { path = a } else { throw CLIError(usage) }
    }
    guard let path else { throw CLIError(usage) }
    let o = try open(path)
    let pages = try o.pageIDs.indices.map { try pageInfo(o.editor($0), id: o.pageIDs[$0]) }
    if json {
        let out: [String: Any] = ["file": o.url.path, "kind": o.kind, "pages": pages]
        let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data, as: UTF8.self))
        return
    }
    print("\(o.url.lastPathComponent)（\(o.kind == "work" ? "作品" : o.kind == "psd" ? "PSD" : "PSD + 1.x のサイドカー")、\(pages.count) ページ）")
    for (i, p) in pages.enumerated() {
        var line = "ページ \(i + 1): \(p["width"]!) × \(p["height"]!)"
        if let t = p["timeline"] as? [String: Any] { line += "、タイムライン \(t["frame_count"]!) コマ \(t["fps"]!) fps" }
        if let r = p["rig"] as? [String: Any] { line += "、リグ（デフォーマ \(r["deformers"]!)）" }
        print(line)
        func tree(_ nodes: [[String: Any]], _ depth: Int) {
            for n in nodes {
                var s = String(repeating: "  ", count: depth + 1) + ((n["children"] != nil) ? "▸ " : "- ") + "\(n["name"]!)"
                if n["visible"] as? Bool == false { s += "（非表示）" }
                if n["switch"] as? Bool == true { s += "（スイッチ）" }
                print(s)
                if let c = n["children"] as? [[String: Any]] { tree(c, depth + 1) }
            }
        }
        tree(p["layers"] as? [[String: Any]] ?? [], 0)
    }
}

// MARK: - export

func export(_ args: [String]) throws {
    var path: String?, out: String?, pageNo = 1, format: String?
    var it = args.makeIterator()
    while let a = it.next() {
        switch a {
        case "-o", "--output": out = it.next()
        case "--page": guard let v = it.next().flatMap(Int.init) else { throw CLIError("--page は数で指定してください") }; pageNo = v
        case "--format": format = it.next()
        default: if path == nil { path = a } else { throw CLIError(usage) }
        }
    }
    guard let path, let out else { throw CLIError(usage) }
    let dest = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
    let e = try page(open(path), pageNo)
    e.commitTransform()

    let fmt = format ?? {
        switch dest.pathExtension.lowercased() {
        case "mp4": return "mp4"
        case "mov": return "prores"
        case "gif": return "gif"
        default: return "png"
        }
    }()
    if fmt == "png" {
        guard let img = e.flattenedImage(), let data = ImageUtil.pngData(img) else { throw CLIError("書き出せませんでした") }
        try data.write(to: dest, options: .atomic)
        print("書き出しました: \(dest.path)（\(img.width) × \(img.height)）")
        return
    }
    guard let movie = MovieFormat(rawValue: fmt == "png-sequence" ? "pngSequence" : fmt) else {
        throw CLIError("--format が分かりません: \(fmt)")
    }
    guard !e.timeline.isEmpty else { throw CLIError("タイムラインがないので動画にできません（作品のページだけ）") }
    // 書き出し設定（範囲・大きさ・背景）はアプリの「動画を書き出す」と同じものを使う
    try MovieExport.export(e.doc, to: dest, values: e.parameterValues, options: e.movieOptions(format: movie))
    print("書き出しました: \(dest.path)（\(e.timeline.frameCount) コマ、\(e.timeline.fps) fps）")
}

// MARK: - 入口

let args = Array(CommandLine.arguments.dropFirst())
do {
    switch args.first {
    case "--skill": print(AgentSkill.markdown(version: version), terminator: "")
    case "--version": print(version)
    case "info": try info(Array(args.dropFirst()))
    case "export": try export(Array(args.dropFirst()))
    case "-h", "--help", "help", nil: print(usage)
    default: throw CLIError(usage)
    }
} catch {
    FileHandle.standardError.write(Data("nanopic: \(error)\n".utf8))
    exit(1)
}
