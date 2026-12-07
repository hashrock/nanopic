import XCTest
@testable import NanopicCore

/// 作品（WorkBook）をランダムな操作列で叩き、参照モデルと食い違わないかを調べる（docs/research/npic-verification.md）。
///
/// 参照モデルは「ページの列。各ページは目印のレイヤー名の列・書き出しの品質・タイムラインの fps を持つ」だけの値。
/// 毎手のあとに、次の性質を確かめる。
/// - ページの列が参照モデルと同じ（ID は並べ替えで変わらない、重複しない、1 枚以上）
/// - 読み込んであるページの中身が参照モデルと同じ（複製したページを触っても元のページは変わらない）
/// - 未保存の印（isDirty）が参照モデルと同じ
/// - 保存のたびに、保存先を新しく開き直すと、ページの順・中身・動き・書き出し設定が戻る（読み込んでいないページも）
/// - 保存に失敗したら、保存先のファイルも WorkBook の状態も変わらない
final class WorkPropertyTests: XCTestCase {
    /// 決まった種から同じ列を出す乱数（SplitMix64）
    struct Rng: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    struct PageModel: Equatable {
        var marks: [String] = []
        var quality: Int?
        var fps: Int?
    }

    struct Model: Equatable {
        var ids: [UUID] = []
        var pages: [UUID: PageModel] = [:]
        var dirty = false
    }

    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    static func observe(_ e: Editor) -> PageModel {
        PageModel(marks: e.doc.layers.map(\.name).filter { $0.hasPrefix("p") },
                  quality: e.doc.publish?.quality,
                  fps: e.timeline.isEmpty ? nil : e.timeline.fps)
    }

    /// パッケージの中のファイルと中身（失敗した保存で変わっていないかを比べる）
    static func snapshot(_ url: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        guard let paths = FileManager.default.subpaths(atPath: url.path) else { return out }
        for p in paths {
            var isDir: ObjCBool = false
            let u = url.appendingPathComponent(p)
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue {
                out[p] = try? Data(contentsOf: u)
            }
        }
        return out
    }

    func check(_ book: WorkBook, _ model: Model, _ trace: [String], file: StaticString = #filePath, line: UInt = #line) {
        let where_ = "\n操作列:\n  " + trace.joined(separator: "\n  ")
        XCTAssertEqual(book.pageIDs, model.ids, "ページの列" + where_, file: file, line: line)
        XCTAssertFalse(book.pageIDs.isEmpty, "ページが 0 枚" + where_, file: file, line: line)
        XCTAssertEqual(Set(book.pageIDs).count, book.pageIDs.count, "ページの ID が重複" + where_, file: file, line: line)
        XCTAssertEqual(book.isDirty, model.dirty, "未保存の印" + where_, file: file, line: line)
        for id in book.pageIDs {
            if let e = book.loadedEditor(id) {
                XCTAssertEqual(Self.observe(e), model.pages[id], "ページ \(id) の中身" + where_, file: file, line: line)
                XCTAssertEqual(e.workPageID, id, where_, file: file, line: line)
            }
        }
    }

    /// 保存先を新しい WorkBook で開き、全ページを読んで参照モデルと比べる
    func checkReopen(_ url: URL, _ model: Model, _ trace: [String], file: StaticString = #filePath, line: UInt = #line) {
        let where_ = "\n操作列:\n  " + trace.joined(separator: "\n  ")
        do {
            let b = try WorkBook(contentsOf: url)
            XCTAssertEqual(b.pageIDs, model.ids, "開き直したページの列" + where_, file: file, line: line)
            for id in b.pageIDs {
                XCTAssertEqual(Self.observe(try b.editor(id)), model.pages[id], "開き直したページ \(id)" + where_, file: file, line: line)
            }
            XCTAssertFalse(b.isDirty, where_, file: file, line: line)
            // パッケージの中に、列にないページのファイルが残っていない
            let names = try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("pages").path)
            let ids = Set(names.compactMap { UUID(uuidString: ($0 as NSString).deletingPathExtension) })
            XCTAssertEqual(ids, Set(model.ids), "pages/ の中身" + where_, file: file, line: line)
        } catch {
            XCTFail("開き直せない: \(error)" + where_, file: file, line: line)
        }
    }

    func testRandomOperations() throws {
        continueAfterFailure = false
        let runs = Int(ProcessInfo.processInfo.environment["NPIC_PROP_RUNS"] ?? "") ?? 8
        let steps = Int(ProcessInfo.processInfo.environment["NPIC_PROP_STEPS"] ?? "") ?? 30
        let from = UInt64(ProcessInfo.processInfo.environment["NPIC_PROP_SEED"] ?? "") ?? 1
        for seed in from..<(from + UInt64(runs)) {
            try run(seed: seed, steps: steps)
        }
    }

    func run(seed: UInt64, steps: Int) throws {
        var rng = Rng(state: seed)
        let dir = try tempDir()
        let first = Editor(width: 8, height: 8)
        var book = WorkBook(editor: first)
        var model = Model()
        model.ids = book.pageIDs
        model.pages[book.pageIDs[0]] = PageModel()
        // まだ作品として保存していないので、保存が要る
        model.dirty = true
        /// 保存した場所ごとの、保存したときの参照モデル
        var saved: [URL: Model] = [:]
        var counter = 0
        var trace: [String] = ["seed \(seed)"]

        func pick() -> UUID { model.ids.randomElement(using: &rng)! }

        for _ in 0..<steps {
            switch Int.random(in: 0..<13, using: &rng) {
            case 0:
                let after: UUID? = Bool.random(using: &rng) ? pick() : nil
                let id = book.addPage(after: after, width: 8, height: 8)
                let i = after.flatMap { model.ids.firstIndex(of: $0) }.map { $0 + 1 } ?? model.ids.count
                model.ids.insert(id, at: i)
                model.pages[id] = PageModel()
                model.dirty = true
                trace.append("add(after: \(after.map { "\(model.ids.firstIndex(of: $0)! + 1)" } ?? "nil"))")
            case 1:
                let src = pick()
                let id = try book.duplicatePage(src)
                model.ids.insert(id, at: model.ids.firstIndex(of: src)! + 1)
                model.pages[id] = model.pages[src]
                model.dirty = true
                trace.append("duplicate(\(model.ids.firstIndex(of: src)! + 1))")
            case 2:
                let id = pick()
                trace.append("delete(\(model.ids.firstIndex(of: id)! + 1) / \(model.ids.count))")
                book.deletePage(id)
                if model.ids.count > 1 {
                    model.ids.removeAll { $0 == id }
                    model.pages[id] = nil
                    model.dirty = true
                }
            case 3:
                let id = pick()
                let to = Int.random(in: -1...(model.ids.count + 1), using: &rng)
                trace.append("move(\(model.ids.firstIndex(of: id)! + 1), to: \(to))")
                book.movePage(id, to: to)
                let i = model.ids.firstIndex(of: id)!
                let t = min(max(to, 0), model.ids.count - 1)
                if t != i {
                    model.ids.remove(at: i)
                    model.ids.insert(id, at: t)
                    model.dirty = true
                }
            case 4, 5:
                let id = pick()
                counter += 1
                try book.editor(id).addLayer(name: "p\(counter)")
                model.pages[id]!.marks.append("p\(counter)")
                model.dirty = true
                trace.append("draw(\(model.ids.firstIndex(of: id)! + 1))")
            case 6:
                let id = pick()
                var s = PublishSettings()
                s.quality = Int.random(in: 1...100, using: &rng)
                try book.editor(id).setPublishSettings(s)
                // 同じ設定をもう一度入れても変更にはならない
                if model.pages[id]!.quality != s.quality { model.dirty = true }
                model.pages[id]!.quality = s.quality
                trace.append("publish(\(model.ids.firstIndex(of: id)! + 1), quality: \(s.quality))")
            case 7:
                let id = pick()
                let e = try book.editor(id)
                let fps = Int.random(in: 1...60, using: &rng)
                if e.timeline.isEmpty, let layer = e.activeLayerID { e.addTrack(layer) }
                e.setTimeline(fps: fps)
                if model.pages[id]!.fps != fps { model.dirty = true }
                model.pages[id]!.fps = fps
                trace.append("animate(\(model.ids.firstIndex(of: id)! + 1), fps: \(fps))")
            case 8:
                let id = pick()
                let r = book.unload(id)
                trace.append("unload(\(model.ids.firstIndex(of: id)! + 1)) -> \(r)")
            case 9:
                // 上書き保存（まだなら最初の場所）
                let url = book.url ?? dir.appendingPathComponent("a.npic")
                try book.write(to: url)
                model.dirty = false
                saved[url] = model
                trace.append("save(\(url.lastPathComponent))")
                checkReopen(url, model, trace)
            case 10:
                // 別名で保存（新しい場所、または前に保存した別の場所に上書き）
                let url = saved.keys.filter { $0 != book.url }.randomElement(using: &rng).flatMap { u in Bool.random(using: &rng) ? u : nil }
                    ?? dir.appendingPathComponent("b\(Int.random(in: 0..<1000, using: &rng)).npic")
                try book.write(to: url)
                model.dirty = false
                saved[url] = model
                trace.append("saveAs(\(url.lastPathComponent))")
                checkReopen(url, model, trace)
            case 11:
                // 保存したものを開き直す（保存していない変更は捨てる）
                guard let (url, m) = saved.randomElement(using: &rng) else { continue }
                book = try WorkBook(contentsOf: url)
                model = m
                trace.append("reopen(\(url.lastPathComponent))")
            default:
                // 保存の失敗: 元の作品の PSD を一時的に隠して、コピーが要るときに失敗させる
                guard let src = book.url else { continue }
                let target = Bool.random(using: &rng) ? src : (saved.keys.filter { $0 != src }.randomElement(using: &rng) ?? src)
                let hidden = dir.appendingPathComponent("hidden-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: src.appendingPathComponent("pages"), to: hidden)
                try FileManager.default.createDirectory(at: src.appendingPathComponent("pages"), withIntermediateDirectories: true)
                let before = Self.snapshot(target)
                let (ids, dirty, url) = (book.pageIDs, book.isDirty, book.url)
                trace.append("failingSave(\(target.lastPathComponent))")
                do {
                    try book.write(to: target)
                    // コピーが要らなかった（全ページが新しいか変わっている）。成功として扱う
                    model.dirty = false
                    saved[target] = model
                    if target == src {
                        try FileManager.default.removeItem(at: hidden)
                    } else {
                        // 元の場所は中身を戻す
                        try FileManager.default.removeItem(at: src.appendingPathComponent("pages"))
                        try FileManager.default.moveItem(at: hidden, to: src.appendingPathComponent("pages"))
                    }
                    trace.append("  -> 成功")
                    checkReopen(target, model, trace)
                    continue
                } catch {
                    XCTAssertEqual(Self.snapshot(target), before, "失敗した保存で保存先が変わった\n" + trace.joined(separator: "\n"))
                    XCTAssertEqual(book.pageIDs, ids)
                    XCTAssertEqual(book.isDirty, dirty)
                    XCTAssertEqual(book.url, url)
                }
                try FileManager.default.removeItem(at: src.appendingPathComponent("pages"))
                try FileManager.default.moveItem(at: hidden, to: src.appendingPathComponent("pages"))
            }
            check(book, model, trace)
        }
    }

    // MARK: - 見つかった穴（docs/research/npic-verification.md）。直すまでは XCTExpectFailure で印を付けておく

    /// 穴 W1: キーのないタイムラインの設定（fps・長さ・ループ）は保存で落ちる
    func testTimelineSettingsWithoutKeysSurviveSave() throws {
        let ed = Editor(width: 8, height: 8)
        ed.setTimeline(fps: 24, frameCount: 96, loop: false)
        let url = try tempDir().appendingPathComponent("a.npic")
        let book = WorkBook(editor: ed)
        try book.write(to: url)
        let e2 = try WorkBook(contentsOf: url).editor(book.pageIDs[0])
        XCTExpectFailure("キーのないタイムラインは isEmpty 扱いで、fps・長さが保存されない（1.x のサイドカーでも同じ）")
        XCTAssertEqual(e2.timeline.fps, 24)
    }

    /// 穴 W2: 開いている作品を Finder で動かす・消すと、読み込んでいないページをコピーできず、別名でも保存できなくなる
    func testSaveAsAfterSourceMovedKeepsUnloadedPages() throws {
        let dir = try tempDir()
        let book = WorkBook(editor: Editor(width: 8, height: 8))
        book.addPage(after: nil, width: 8, height: 8)
        let a = dir.appendingPathComponent("a.npic")
        try book.write(to: a)
        let opened = try WorkBook(contentsOf: a)
        try opened.editor(opened.pageIDs[0]).addLayer(name: "p描いた")
        try FileManager.default.moveItem(at: a, to: dir.appendingPathComponent("動かした.npic"))
        XCTExpectFailure("2 ページ目を読み込んでいないので、元の場所にないとコピーできず保存全体が失敗する")
        XCTAssertNoThrow(try opened.write(to: dir.appendingPathComponent("別名.npic")))
    }

    /// 穴 W3: book.json に同じページが 2 度書かれていると、開けるが保存できない
    func testDuplicatePageIDInManifest() throws {
        let url = try tempDir().appendingPathComponent("a.npic")
        let book = WorkBook(editor: Editor(width: 8, height: 8))
        try book.write(to: url)
        let id = book.pageIDs[0]
        let manifest = #"{"version": 1, "pages": [{"id": "\#(id.uuidString)"}, {"id": "\#(id.uuidString)"}]}"#
        try Data(manifest.utf8).write(to: url.appendingPathComponent("book.json"))
        let opened = try WorkBook(contentsOf: url)
        XCTExpectFailure("重複した ID をそのまま列にするので、保存で同じファイルを 2 度コピーしようとして失敗する")
        XCTAssertEqual(opened.pageIDs, [id])
        XCTAssertNoThrow(try opened.write(to: url))
    }

    /// 穴 W4: 読めなかったページの動き（json）は、ページを変えないまま保存すると壊れたまま残る
    func testBrokenPageInfoIsRewritten() throws {
        let ed = Editor(width: 8, height: 8)
        ed.addLayer(name: "p")
        ed.addTrack(ed.activeLayerID!)
        let url = try tempDir().appendingPathComponent("a.npic")
        let book = WorkBook(editor: ed)
        try book.write(to: url)
        let json = Work.pageURL(url, ed.workPageID!, "json")
        try Data("{".utf8).write(to: json)
        let opened = try WorkBook(contentsOf: url)
        opened.addPage(after: nil, width: 8, height: 8)
        try opened.write(to: url)
        XCTExpectFailure("Work.swift のコメントは「次に保存するとき書き直す」だが、変えていないページはコピーされる")
        XCTAssertNotEqual(try Data(contentsOf: json), Data("{".utf8))
    }
}
