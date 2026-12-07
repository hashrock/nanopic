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
        try XCTUnwrap(FileManager.default.subpathsOfDirectory(atPath: url.path)).sorted()
    }

    func testRoundTrip() throws {
        let (ed, _, _) = animated()
        XCTAssertTrue(ed.needsWork)
        ed.doc.publish = PublishSettings()
        let url = try tempDir().appendingPathComponent("作品.npic")
        try ed.writeWork(to: url)
        let id = try XCTUnwrap(ed.workPageID)
        XCTAssertEqual(try files(url), ["book.json", "pages", "pages/\(id.uuidString).json", "pages/\(id.uuidString).psd"])

        let ed2 = Editor(width: 1, height: 1)
        ed2.load(work: try Work.read(url), url: url)
        XCTAssertEqual(ed2.workPageID, id)
        XCTAssertEqual(ed2.fileURL, url)
        XCTAssertEqual(ed2.timeline, ed.timeline)
        XCTAssertEqual(ed2.doc.publish, ed.doc.publish)
        XCTAssertFalse(ed2.isDirty)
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
        try ed.writeWork(to: url)
        let id = try XCTUnwrap(ed.workPageID)
        ed.removeTrack(of: mouth)
        XCTAssertFalse(ed.needsWork)
        try ed.writeWork(to: url)
        XCTAssertEqual(ed.workPageID, id)
        XCTAssertEqual(try files(url), ["book.json", "pages", "pages/\(id.uuidString).psd"])
        XCTAssertEqual(try Work.read(url).pageID, id)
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
        try ed2.writeWork(to: work)
        XCTAssertEqual(try Work.read(work).sidecar.timeline, ed.timeline)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["作品.nanopic", "作品.npic", "作品.psd"])
    }

    func testManifestToleratesUnknownFields() throws {
        let m = try JSONDecoder().decode(Work.Manifest.self, from: Data(#"{"pages": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF"}], "future": 1}"#.utf8))
        XCTAssertEqual(m.version, Work.currentVersion)
        XCTAssertEqual(m.pages.count, 1)
    }

    func testRejectsNewerVersion() throws {
        let url = try tempDir().appendingPathComponent("作品.npic")
        try Editor(width: 8, height: 8).writeWork(to: url)
        let manifest = url.appendingPathComponent("book.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        json["version"] = Work.currentVersion + 1
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        XCTAssertThrowsError(try Work.read(url)) { error in
            guard case Work.WorkError.newerVersion = error else { return XCTFail("\(error)") }
        }
    }

    /// ページの動きが壊れていても絵は開く
    func testBrokenPageInfoStillOpens() throws {
        let (ed, _, _) = animated()
        let url = try tempDir().appendingPathComponent("作品.npic")
        try ed.writeWork(to: url)
        try Data("{".utf8).write(to: Work.pageURL(url, ed.workPageID!, "json"))
        let c = try Work.read(url)
        XCTAssertNil(c.sidecar.timeline)
        XCTAssertEqual(c.doc.width, 32)
    }
}
