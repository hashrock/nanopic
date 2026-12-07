import XCTest
@testable import NanopicCore
@testable import NanopicAgent

final class SwitchFolderTests: XCTestCase {
    /// 「表情」フォルダーに 通常・笑顔・驚き（下から）
    func editor() -> (Editor, folder: UUID, kids: [UUID]) {
        let ed = Editor(width: 32, height: 32)
        ed.addFolder(name: "表情")
        let folder = ed.activeLayerID!
        var kids: [UUID] = []
        for name in ["通常", "笑顔", "驚き"] {
            ed.addLayer(name: name)
            let id = ed.activeLayerID!
            ed.moveLayer(id, relativeTo: folder, placement: .into)
            kids.append(id)
        }
        return (ed, folder, kids)
    }

    func visibleNames(_ ed: Editor, _ folder: UUID) -> [String] {
        ed.doc.node(folder)!.children.filter(\.visible).map(\.name)
    }

    func testTurningOnKeepsActiveChildOnly() {
        let (ed, folder, kids) = editor()
        ed.setActiveLayer(kids[1])
        ed.setSwitch(folder, true)
        XCTAssertEqual(visibleNames(ed, folder), ["笑顔"])
        ed.undo()
        XCTAssertFalse(ed.doc.node(folder)!.isSwitch)
        XCTAssertEqual(visibleNames(ed, folder).count, 3)
    }

    func testEyeActsLikeRadio() {
        let (ed, folder, kids) = editor()
        ed.setSwitch(folder, true)
        ed.toggleVisibility(kids[0])
        XCTAssertEqual(visibleNames(ed, folder), ["通常"])
        ed.toggleVisibility(kids[0])
        XCTAssertEqual(visibleNames(ed, folder), ["通常"], "表示中の子は隠せない")
        ed.undo()
        XCTAssertEqual(visibleNames(ed, folder).count, 1)
        XCTAssertNotEqual(visibleNames(ed, folder), ["通常"])
    }

    func testSelectingHiddenChildRevealsIt() {
        let (ed, folder, kids) = editor()
        ed.setActiveLayer(kids[2])
        ed.setSwitch(folder, true)
        ed.setActiveLayer(kids[0])
        XCTAssertEqual(visibleNames(ed, folder), ["通常"])
        XCTAssertEqual(ed.activeLayerID, kids[0])
        XCTAssertTrue(ed.canPaintOnActiveLayer)
    }

    func testNewLayerInsideSwitchBecomesTheShownOne() {
        let (ed, folder, kids) = editor()
        ed.setSwitch(folder, true)
        ed.setActiveLayer(kids[0])
        ed.addLayer(name: "泣き")
        XCTAssertEqual(visibleNames(ed, folder), ["泣き"])
    }

    func testSidecarRoundTrip() throws {
        let (ed, folder, kids) = editor()
        ed.setActiveLayer(kids[1])
        ed.setSwitch(folder, true)
        ed.prepareForSave()
        // 1.x の版でも読めるよう、サイドカーにも書く
        XCTAssertEqual(ed.sidecar.switchFolders, [ed.doc.node(folder)!.psdID])
        XCTAssertFalse(ed.sidecar.isEmpty)

        let data = try PSD.write(ed.doc)
        let sidecar = try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(ed.sidecar))
        let ed2 = Editor(width: 1, height: 1)
        ed2.load(try PSD.read(data), url: nil, sidecar: sidecar)
        let f2 = try XCTUnwrap(node(ed2.doc, "表情"))
        XCTAssertTrue(f2.isSwitch)
        XCTAssertEqual(f2.children.filter(\.visible).map(\.name), ["笑顔"])
    }

    /// スイッチの印は PSD そのものに入り、サイドカーなしで開いても戻る
    func testSwitchSurvivesInPSDAlone() throws {
        let (ed, folder, kids) = editor()
        ed.addFolder(name: "ふつう")
        ed.setActiveLayer(kids[1])
        ed.setSwitch(folder, true)
        ed.prepareForSave()
        let data = try PSD.write(ed.doc)
        XCTAssertEqual(occurrences(of: switchFolderKey, in: data), 1, "印はスイッチのフォルダーにだけ付く")

        let plain = try PSD.read(data)
        let f = try XCTUnwrap(node(plain, "表情"))
        XCTAssertTrue(f.isSwitch)
        XCTAssertEqual(f.children.filter(\.visible).map(\.name), ["笑顔"], "選んでいる子だけを表示で保存")
        XCTAssertFalse(try XCTUnwrap(node(plain, "ふつう")).isSwitch)

        let ed2 = Editor(width: 1, height: 1)
        ed2.load(plain, url: nil)
        XCTAssertTrue(try XCTUnwrap(node(ed2.doc, "表情")).isSwitch)
    }

    /// 1.x で保存した PSD（印がサイドカーにだけある）も、サイドカーと一緒に開けばスイッチになる。保存し直すと PSD にも入る
    func testLegacySidecarOnlySwitch() throws {
        let (ed, folder, kids) = editor()
        ed.setActiveLayer(kids[2])
        ed.setSwitch(folder, true)
        ed.prepareForSave()
        let sidecar = ed.sidecar
        var legacy = ed.doc
        legacy.modify(folder) { $0.isSwitch = false }
        let data = try PSD.write(legacy)
        XCTAssertEqual(occurrences(of: switchFolderKey, in: data), 0)

        let ed2 = Editor(width: 1, height: 1)
        ed2.load(try PSD.read(data), url: nil, sidecar: sidecar)
        XCTAssertTrue(try XCTUnwrap(node(ed2.doc, "表情")).isSwitch)
        ed2.prepareForSave()
        XCTAssertTrue(try XCTUnwrap(node(PSD.read(PSD.write(ed2.doc)), "表情")).isSwitch)
    }

    private func node(_ doc: DocumentState, _ name: String) -> LayerNode? {
        var found: LayerNode?
        doc.forEachNode { if $0.name == name { found = $0 } }
        return found
    }

    private func occurrences(of key: String, in data: Data) -> Int {
        let k = [UInt8]("8BIM\(key)".utf8), b = [UInt8](data)
        guard b.count >= k.count else { return 0 }
        return (0...(b.count - k.count)).filter { b[$0] == k[0] && Array(b[$0..<$0 + k.count]) == k }.count
    }
}

extension SwitchFolderTests {
    func testAgentSwitch() throws {
        let (ed, folder, kids) = editor()
        let tb = AgentToolbox(editor: ed)
        _ = try tb.call("update_layer", ["layer_id": folder.uuidString, "switch": true])
        XCTAssertTrue(ed.doc.node(folder)!.isSwitch)
        _ = try tb.call("update_layer", ["layer_id": kids[0].uuidString, "visible": true])
        XCTAssertEqual(visibleNames(ed, folder), ["通常"])
        XCTAssertThrowsError(try tb.call("update_layer", ["layer_id": kids[0].uuidString, "visible": false]))
        XCTAssertThrowsError(try tb.call("update_layer", ["layer_id": kids[1].uuidString, "switch": true]))
        let info = try JSONSerialization.jsonObject(with: Data(tb.json(tb.documentInfo()).utf8)) as! [String: Any]
        let top = (info["layers"] as! [[String: Any]]).first { $0["name"] as? String == "表情" }!
        XCTAssertEqual(top["switch"] as? Bool, true)
    }
}
