import XCTest
@testable import NanopicCore
@testable import NanopicAgent

final class TextToolTests: XCTestCase {
    /// 範囲の中で、不透明度が threshold を超える画素の外接矩形
    private func opaqueBounds(_ tiles: TileMap, in r: IntRect, threshold: UInt8 = 0) -> IntRect {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        for y in r.minY..<r.maxY {
            for x in r.minX..<r.maxX where tiles.pixel(x, y).3 > threshold {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        return minX == .max ? .zero : IntRect(minX: minX, minY: minY, maxX: maxX + 1, maxY: maxY + 1)
    }

    func testDrawTextNearOriginInMainColorAndUndo() {
        let ed = Editor(width: 400, height: 200)
        let lid = ed.doc.activeLayerID!
        ed.mainColor = SIMD3(1, 0, 0)
        ed.textSettings.size = 40
        XCTAssertTrue(ed.drawText("Hello", at: CGPoint(x: 50, y: 60)))
        let t = ed.doc.node(lid)!.tiles
        let b = opaqueBounds(t, in: ed.doc.bounds)
        XCTAssertFalse(b.isEmpty)
        // 左上をクリックした所に合わせて、その右下に描かれる
        XCTAssertEqual(Double(b.minX), 50, accuracy: 8)
        XCTAssertGreaterThanOrEqual(b.minY, 60)
        XCTAssertLessThan(b.minY, 60 + 40)
        XCTAssertLessThanOrEqual(b.maxY, 60 + 60)
        XCTAssertGreaterThan(b.width, 60)
        // 描画色で塗られている
        var found = false
        for y in b.minY..<b.maxY {
            for x in b.minX..<b.maxX {
                let p = t.pixel(x, y)
                if p.3 == 255 { XCTAssertEqual(p.0, 255); XCTAssertEqual(p.1, 0); XCTAssertEqual(p.2, 0); found = true }
            }
        }
        XCTAssertTrue(found)
        // 取り消し 1 回で消える
        ed.undo()
        XCTAssertTrue(opaqueBounds(ed.doc.node(lid)!.tiles, in: ed.doc.bounds).isEmpty)
        XCTAssertFalse(ed.canUndo)
        XCTAssertTrue(ed.canRedo)
    }

    func testLargerSizeMakesLargerText() {
        let small = TextRasterizer.mask("Ab", settings: TextSettings(size: 20), origin: .zero).bounds
        let large = TextRasterizer.mask("Ab", settings: TextSettings(size: 80), origin: .zero).bounds
        XCTAssertGreaterThan(large.width, small.width * 3)
        XCTAssertGreaterThan(large.height, small.height * 3)
    }

    func testMultipleLinesAndJapanese() {
        let one = TextRasterizer.mask("あいう", settings: TextSettings(size: 30), origin: .zero).bounds
        XCTAssertFalse(one.isEmpty)
        let two = TextRasterizer.mask("あいう\nえお", settings: TextSettings(size: 30), origin: .zero).bounds
        XCTAssertGreaterThan(two.height, one.height + 20)
    }

    func testSelectionLimitsText() {
        let ed = Editor(width: 400, height: 200)
        let lid = ed.doc.activeLayerID!
        ed.textSettings.size = 60
        // 左半分だけ選ぶ
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 200), transform: nil), op: .replace)
        XCTAssertTrue(ed.drawText("WWWWWW", at: CGPoint(x: 20, y: 20)))
        let t = ed.doc.node(lid)!.tiles
        XCTAssertFalse(opaqueBounds(t, in: IntRect(x: 0, y: 0, width: 100, height: 200)).isEmpty)
        XCTAssertTrue(opaqueBounds(t, in: IntRect(x: 100, y: 0, width: 300, height: 200)).isEmpty)
    }

    func testEmptyTextAndLockedLayerDoNothing() {
        let ed = Editor(width: 200, height: 100)
        XCTAssertFalse(ed.drawText("   ", at: CGPoint(x: 10, y: 10)))
        XCTAssertFalse(ed.canUndo)
        let lid = ed.doc.activeLayerID!
        ed.setLayerProperty(lid, label: "lock") { $0.locked = true }
        XCTAssertFalse(ed.drawText("A", at: CGPoint(x: 10, y: 10)))
    }

    func testOutsideCanvasIsIgnored() {
        let ed = Editor(width: 100, height: 100)
        XCTAssertFalse(ed.drawText("A", at: CGPoint(x: 500, y: 500)))
        XCTAssertFalse(ed.canUndo)
    }

    func testUnknownFontFallsBackToSystem() {
        let s = TextSettings(fontFamily: "No Such Font Family 123", size: 24)
        XCTAssertFalse(TextRasterizer.mask("A", settings: s, origin: .zero).bounds.isEmpty)
        XCTAssertFalse(TextSettings.availableFamilies().isEmpty)
    }

    func testSettingsCodableAndAdoptedAcrossDocuments() throws {
        let a = Editor(width: 10, height: 10), b = Editor(width: 10, height: 10)
        a.textSettings = TextSettings(fontFamily: "Helvetica", size: 72, antialias: false)
        b.adoptToolState(from: a)
        XCTAssertEqual(b.textSettings, a.textSettings)
        let back = try JSONDecoder().decode(TextSettings.self, from: JSONEncoder().encode(a.textSettings))
        XCTAssertEqual(back, a.textSettings)
    }

    func testShortcutForTextTool() {
        XCTAssertEqual(ShortcutMap.defaults.target(for: KeyChord("t")), .tool(.text))
        // 保存してあった割り当て（文字ツールがない）にも、空いていれば足す
        var old = ShortcutMap(bindings: ShortcutMap.defaults.bindings.filter { $0.target != .tool(.text) })
        old.addDefaults(for: [.tool(.text)])
        XCTAssertEqual(old.target(for: KeyChord("t")), .tool(.text))
        // T をほかに使っていれば足さない
        var used = ShortcutMap(bindings: ShortcutMap.defaults.bindings.filter { $0.target != .tool(.text) })
        used.assign(KeyChord("t"), to: .tool(.fill))
        used.addDefaults(for: [.tool(.text)])
        XCTAssertEqual(used.target(for: KeyChord("t")), .tool(.fill))
        XCTAssertTrue(used.chords(for: .tool(.text)).isEmpty)
    }

    func testAgentDrawText() throws {
        let ed = Editor(width: 300, height: 100)
        let tb = AgentToolbox(editor: ed)
        let c = try tb.call("draw_text", ["text": "Hi", "x": 20, "y": 10, "size": 40, "color": "#00FF00"])
        let t = c.compactMap { if case let .text(s) = $0 { return s } else { return nil } }.joined()
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any])
        let b = try XCTUnwrap(out["bounds"] as? [String: Int])
        XCTAssertGreaterThan(b["width"] ?? 0, 10)
        let r = IntRect(x: b["x"]!, y: b["y"]!, width: b["width"]!, height: b["height"]!)
        let found = opaqueBounds(ed.doc.activeLayer!.tiles, in: ed.doc.bounds, threshold: 254)
        XCTAssertFalse(found.isEmpty)
        XCTAssertEqual(found.intersection(r), found)
        XCTAssertEqual(ed.doc.activeLayer!.tiles.pixel(found.minX, found.minY).3 > 0, true)
        XCTAssertThrowsError(try tb.call("draw_text", ["text": "Hi", "x": 20]))
        XCTAssertThrowsError(try tb.call("draw_text", ["text": "Hi", "x": 20, "y": 10, "size": 0]))
    }
}
