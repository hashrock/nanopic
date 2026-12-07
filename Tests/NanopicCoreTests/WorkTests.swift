import ImageIO
import XCTest
@testable import NanopicCore

/// 作品パッケージ（.npic）の読み書き
final class WorkTests: XCTestCase {
    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// 「口」スイッチ（閉じ・あ）にタイムラインのキーを打った書類
    func animated() -> (Editor, mouth: UUID, open: UUID) {
        let ed = Editor(width: 32, height: 32)
        ed.addFolder(name: "口")
        let mouth = ed.activeLayerID!
        var kids: [UUID] = []
        for name in ["閉じ", "あ"] {
            ed.addLayer(name: name)
            let id = ed.activeLayerID!
            ed.moveLayer(id, relativeTo: mouth, placement: .into)
            kids.append(id)
        }
        ed.setActiveLayer(kids[0])
        ed.setSwitch(mouth, true)
        ed.addTrack(mouth)
        ed.setTimeline(fps: 24, frameCount: 48, loop: false)
        ed.setKey(layer: ed.doc.node(mouth)!.psdID, TimelineKey(frame: 10, child: ed.doc.node(kids[1])!.psdID))
        return (ed, mouth, kids[1])
    }

    func files(_ url: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: url.path).sorted()
    }

    /// 各ページの目印のレイヤー（名前が「p」で始まる）
    func marks(_ book: WorkBook) throws -> [String] {
        try book.pageIDs.map { try book.editor($0).doc.layers.map(\.name).first { $0.hasPrefix("p") } ?? "" }
    }

    func testRoundTrip() throws {
        let (ed, _, _) = animated()
        XCTAssertTrue(ed.needsWork)
        ed.doc.publish = PublishSettings()
        let url = try tempDir().appendingPathComponent("作品.npic")
        let book = WorkBook(editor: ed)
        try book.write(to: url)
        let id = try XCTUnwrap(ed.workPageID)
        XCTAssertEqual(try files(url), ["book.json", "pages", "pages/\(id.uuidString).json", "pages/\(id.uuidString).psd",
                                        "thumbs", "thumbs/\(id.uuidString).png"])
        XCTAssertFalse(book.isDirty)
        XCTAssertEqual(ed.fileURL, url)

        let book2 = try WorkBook(contentsOf: url)
        let ed2 = try book2.editor(id)
        XCTAssertEqual(book2.pageIDs, [id])
        XCTAssertEqual(ed2.workPageID, id)
        XCTAssertEqual(ed2.fileURL, url)
        XCTAssertEqual(ed2.timeline, ed.timeline)
        XCTAssertEqual(ed2.doc.publish, ed.doc.publish)
        XCTAssertFalse(book2.isDirty)
        var m2: LayerNode?
        ed2.doc.forEachNode { if $0.name == "口" { m2 = $0 } }
        XCTAssertEqual(m2?.isSwitch, true)
        ed2.goToFrame(12)
        XCTAssertEqual(m2.flatMap { ed2.doc.node($0.id) }?.children.first(where: \.visible)?.name, "あ")
    }

    /// 上書きしてもページの ID は変わらず、動きがなくなればページの json を置かない
    func testOverwriteKeepsPageID() throws {
        let (ed, mouth, _) = animated()
        let url = try tempDir().appendingPathComponent("作品.npic")
        let book = WorkBook(editor: ed)
        try book.write(to: url)
        let id = try XCTUnwrap(ed.workPageID)
        ed.removeTrack(of: mouth)
        XCTAssertFalse(ed.needsWork)
        XCTAssertTrue(book.isDirty)
        try book.write(to: url)
        XCTAssertEqual(ed.workPageID, id)
        XCTAssertEqual(try files(url), ["book.json", "pages", "pages/\(id.uuidString).psd", "thumbs", "thumbs/\(id.uuidString).png"])
        XCTAssertEqual(try WorkBook(contentsOf: url).pageIDs, [id])
    }

    /// ページを足す・複製する・並べ替える・消す。開き直すと順番どおりで、開いたページだけ読み込む
    func testPages() throws {
        let ed = Editor(width: 16, height: 8)
        ed.addLayer(name: "p1")
        let book = WorkBook(editor: ed)
        let first = try XCTUnwrap(ed.workPageID)
        let second = book.addPage(after: first, width: 16, height: 8)
        try book.editor(second).addLayer(name: "p2")
        let copy = try book.duplicatePage(first)
        XCTAssertEqual(book.pageIDs, [first, copy, second])
        XCTAssertEqual(try marks(book), ["p1", "p1", "p2"])
        book.movePage(second, to: 0)
        XCTAssertEqual(book.pageIDs, [second, first, copy])
        book.deletePage(first)
        XCTAssertEqual(book.pageIDs, [second, copy])
        XCTAssertTrue(book.isDirty)

        let url = try tempDir().appendingPathComponent("漫画.npic")
        try book.write(to: url)
        XCTAssertFalse(book.isDirty)
        XCTAssertEqual(try files(url).filter { $0.hasSuffix(".psd") }.count, 2, "消したページは入らない")

        let book2 = try WorkBook(contentsOf: url)
        XCTAssertEqual(book2.pageIDs, [second, copy])
        XCTAssertNotNil(book2.loadedEditor(second), "開くと最初のページだけ読み込む")
        XCTAssertNil(book2.loadedEditor(copy))
        XCTAssertEqual(try marks(book2), ["p2", "p1"])
        XCTAssertEqual(try book2.editor(copy).doc.width, 16)
    }

    /// 最後の 1 ページは消せない
    func testCannotDeleteLastPage() {
        let book = WorkBook(editor: Editor(width: 8, height: 8))
        let id = book.pageIDs[0]
        book.deletePage(id)
        XCTAssertEqual(book.pageIDs, [id])
        XCTAssertFalse(book.structureChanged)
    }

    /// 読み込んでいないページ・変えていないページは、前の作品のファイルをそのまま使う。別の場所に保存してもページは揃う
    func testUnchangedPagesAreCopied() throws {
        let book = WorkBook(editor: Editor(width: 8, height: 8))
        let b = book.addPage(after: nil, width: 8, height: 8)
        let dir = try tempDir()
        let url = dir.appendingPathComponent("作品.npic")
        try book.write(to: url)
        let psdB = Work.pageURL(url, b, "psd")
        let before = try Data(contentsOf: psdB)

        let book2 = try WorkBook(contentsOf: url)
        let a = book2.pageIDs[0]
        try book2.editor(a).addLayer(name: "p足した")
        try book2.write(to: url)
        XCTAssertNil(book2.loadedEditor(b), "保存のために読み込まない")
        XCTAssertEqual(try Data(contentsOf: psdB), before)

        let other = dir.appendingPathComponent("別名.npic")
        try book2.write(to: other)
        XCTAssertEqual(book2.url, other)
        let book3 = try WorkBook(contentsOf: other)
        XCTAssertEqual(book3.pageIDs, [a, b])
        XCTAssertEqual(try book3.editor(b).doc.width, 8)
        XCTAssertEqual(try marks(book3), ["p足した", ""])
    }

    /// サムネイルは保存のときに書き、読み込んでいないページでも一覧に出せる。長辺は 256px
    func testThumbnails() throws {
        let book = WorkBook(editor: Editor(width: 1024, height: 512))
        let b = book.addPage(after: nil, width: 1024, height: 512)
        XCTAssertNil(book.savedThumbnailURL(b), "保存するまではない")
        let url = try tempDir().appendingPathComponent("作品.npic")
        try book.write(to: url)
        let book2 = try WorkBook(contentsOf: url)
        XCTAssertNil(book2.loadedEditor(b))
        let t = try XCTUnwrap(book2.savedThumbnailURL(b))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(t as CFURL, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual([img.width, img.height], [256, 128])
        // 読み込まずに保存し直してもサムネイルは残る
        try book2.editor(book2.pageIDs[0]).addLayer(name: "x")
        try book2.write(to: url)
        XCTAssertNotNil(book2.savedThumbnailURL(b))
    }

    /// 変更のない保存済みのページは手放せる。変更があれば手放さない
    func testUnload() throws {
        let book = WorkBook(editor: Editor(width: 8, height: 8))
        let b = book.addPage(after: nil, width: 8, height: 8)
        XCTAssertFalse(book.unload(b), "まだ保存していない")
        try book.write(to: try tempDir().appendingPathComponent("作品.npic"))
        XCTAssertTrue(book.unload(b))
        XCTAssertNil(book.loadedEditor(b))
        try book.editor(b).addLayer(name: "x")
        XCTAssertFalse(book.unload(b))
    }

    /// 1.x のサイドカー付き PSD を開いて作品として保存すると、動きが作品に移る（元のファイルはそのまま）
    func testConvertFromSidecarPSD() throws {
        let (ed, _, _) = animated()
        let dir = try tempDir()
        let psd = dir.appendingPathComponent("作品.psd")
        ed.prepareForSave()
        try PSD.write(ed.doc).write(to: psd)
        try ed.sidecar.write(for: psd)

        let ed2 = Editor(width: 1, height: 1)
        ed2.load(try PSD.read(Data(contentsOf: psd)), url: psd, sidecar: try XCTUnwrap(Sidecar.read(for: psd)))
        XCTAssertTrue(ed2.needsWork)
        XCTAssertNil(ed2.workPageID)
        let work = dir.appendingPathComponent("作品.npic")
        try WorkBook(editor: ed2).write(to: work)
        let reopened = try WorkBook(contentsOf: work)
        XCTAssertEqual(try reopened.editor(reopened.pageIDs[0]).timeline, ed.timeline)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["作品.nanopic", "作品.npic", "作品.psd"])
    }

    func testManifestToleratesUnknownFields() throws {
        let m = try JSONDecoder().decode(Work.Manifest.self, from: Data(#"{"pages": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF"}], "future": 1}"#.utf8))
        XCTAssertEqual(m.version, Work.currentVersion)
        XCTAssertEqual(m.pages.count, 1)
    }

    func testRejectsNewerVersion() throws {
        let url = try tempDir().appendingPathComponent("作品.npic")
        try WorkBook(editor: Editor(width: 8, height: 8)).write(to: url)
        let manifest = url.appendingPathComponent("book.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        json["version"] = Work.currentVersion + 1
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        XCTAssertThrowsError(try WorkBook(contentsOf: url)) { error in
            guard case Work.WorkError.newerVersion = error else { return XCTFail("\(error)") }
        }
    }

    /// ページの動きが壊れていても絵は開く
    func testBrokenPageInfoStillOpens() throws {
        let (ed, _, _) = animated()
        let url = try tempDir().appendingPathComponent("作品.npic")
        try WorkBook(editor: ed).write(to: url)
        try Data("{".utf8).write(to: Work.pageURL(url, ed.workPageID!, "json"))
        let book = try WorkBook(contentsOf: url)
        let e = try book.editor(book.pageIDs[0])
        XCTAssertTrue(e.timeline.isEmpty)
        XCTAssertEqual(e.doc.width, 32)
    }
}
