import XCTest
@testable import NanopicCore
@testable import NanopicAgent
import simd

final class ColorAdjustTests: XCTestCase {
    func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ e: Float = 0.01, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(simd_length(a - b), e, "\(a) != \(b)", file: file, line: line)
    }

    func testFormulas() {
        let red = SIMD3<Float>(1, 0, 0)
        near(ColorAdjustment().apply(SIMD3(0.3, 0.6, 0.2)), SIMD3(0.3, 0.6, 0.2))
        near(ColorAdjustment(hue: 180).apply(red), SIMD3(0, 1, 1))
        near(ColorAdjustment(hue: 120).apply(red), SIMD3(0, 1, 0))
        let gray = ColorAdjustment(saturation: -100).apply(SIMD3(0.8, 0.2, 0.2))
        XCTAssertEqual(gray.x, gray.y, accuracy: 0.001)
        XCTAssertEqual(gray.y, gray.z, accuracy: 0.001)
        near(ColorAdjustment(lightness: 100).apply(red), SIMD3(1, 1, 1))
        near(ColorAdjustment(lightness: -100).apply(red), SIMD3(0, 0, 0))
        // コントラストを上げると中間から離れ、下げると近づく
        XCTAssertGreaterThan(ColorAdjustment(contrast: 50).apply(SIMD3(repeating: 0.7)).x, 0.7)
        XCTAssertLessThan(ColorAdjustment(contrast: -50).apply(SIMD3(repeating: 0.7)).x, 0.7)
        XCTAssertGreaterThan(ColorAdjustment(brightness: 40).apply(SIMD3(repeating: 0.5)).x, 0.5)
    }

    func editorWithRedSquare() -> Editor {
        let ed = Editor(width: 200, height: 200)
        ed.mainColor = SIMD3(1, 0, 0)
        ed.lassoFill(path: CGPath(rect: CGRect(x: 20, y: 20, width: 100, height: 100), transform: nil))
        return ed
    }

    func testPreviewDoesNotChangeLayerUntilCommit() {
        let ed = editorWithRedSquare()
        let id = ed.activeLayerID!
        XCTAssertTrue(ed.previewAdjustment(ColorAdjustment(hue: 180)))
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(50, 50).0, 255, "プレビュー中はレイヤーの中身を変えない")
        // 表示（合成）には反映される
        let shown = Compositor.compositeFull(ed.doc, options: ed.compositeOptions())
        XCTAssertEqual(shown[(50 * 200 + 50) * 4], 0)
        XCTAssertEqual(shown[(50 * 200 + 50) * 4 + 1], 255)
        ed.cancelAdjustment()
        XCTAssertNil(ed.adjustment)
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(50, 50).0, 255)

        ed.previewAdjustment(ColorAdjustment(hue: 180))
        ed.commitAdjustment()
        let p = ed.doc.node(id)!.tiles.pixel(50, 50)
        XCTAssertEqual(p.0, 0)
        XCTAssertEqual(p.1, 255)
        XCTAssertEqual(p.3, 255)
        ed.undo()
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(50, 50).0, 255)
    }

    func testSelectionLimitsAdjustment() {
        let ed = editorWithRedSquare()
        let id = ed.activeLayerID!
        ed.select(path: CGPath(rect: CGRect(x: 20, y: 20, width: 50, height: 100), transform: nil), op: .replace)
        ed.previewAdjustment(ColorAdjustment(hue: 120))
        ed.commitAdjustment()
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(40, 50).1, 255)
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(100, 50).0, 255, "選択範囲の外は変えない")
    }

    func testAgentAdjustColor() throws {
        let ed = editorWithRedSquare()
        let tb = AgentToolbox(editor: ed)
        _ = try tb.call("adjust_color", ["hue": 180])
        XCTAssertEqual(ed.doc.activeLayer!.tiles.pixel(50, 50).2, 255)
        XCTAssertNil(ed.adjustment)
    }

    // MARK: - 輝度を透明度に変換

    func testLumaToAlphaFormula() {
        // 白は透明、黒はそのまま、灰色は黒の半透明、色は残る
        XCTAssertEqual(LumaToAlpha.apply(SIMD3(1, 1, 1), alpha: 1).alpha, 0, accuracy: 0.001)
        let black = LumaToAlpha.apply(SIMD3(0, 0, 0), alpha: 1)
        XCTAssertEqual(black.alpha, 1, accuracy: 0.001)
        near(black.color, SIMD3(0, 0, 0))
        let gray = LumaToAlpha.apply(SIMD3(repeating: 0.6), alpha: 0.5)
        XCTAssertEqual(gray.alpha, 0.2, accuracy: 0.001, "元の不透明度 ×（1 − 輝度）")
        near(gray.color, SIMD3(0, 0, 0))
        let red = LumaToAlpha.apply(SIMD3(1, 0, 0), alpha: 1)
        near(red.color, SIMD3(1, 0, 0))
        // 色味は残る。白の上に重ねると、輝度より明るいチャンネルは元の値に戻る
        let c = SIMD3<Float>(0.9, 0.5, 0.4)
        let r = LumaToAlpha.apply(c, alpha: 1)
        XCTAssertGreaterThan(r.color.x, r.color.y)
        XCTAssertEqual(r.color.x * r.alpha + 1 - r.alpha, 0.9, accuracy: 0.001)
    }

    func editorWithScan() -> (Editor, UUID) {
        let ed = Editor(width: 200, height: 200)
        ed.mainColor = SIMD3(1, 1, 1)
        ed.fillSelection()  // 白い紙
        ed.mainColor = SIMD3(0, 0, 0)
        ed.lassoFill(path: CGPath(rect: CGRect(x: 40, y: 40, width: 20, height: 120), transform: nil))  // 黒い線
        ed.mainColor = SIMD3(1, 0, 0)
        ed.lassoFill(path: CGPath(rect: CGRect(x: 140, y: 40, width: 20, height: 120), transform: nil))  // 赤い線
        return (ed, ed.activeLayerID!)
    }

    func testLumaToAlphaOnLayerAndUndo() {
        let (ed, id) = editorWithScan()
        ed.lumaToAlpha()
        let px = { ed.doc.node(id)!.tiles.pixel($0, $1) }
        XCTAssertEqual(px(10, 10).3, 0, "白い紙は透明")
        XCTAssertEqual(px(50, 50).3, 255, "黒い線は不透明のまま")
        XCTAssertEqual(px(50, 50).0, 0)
        let r = px(150, 50)
        XCTAssertEqual(r.0, r.3, "赤は赤のまま（premultiplied で R = A）")
        XCTAssertEqual(r.1, 0)
        XCTAssertEqual(Int(r.3), Int((1 - 0.299) * 255 + 0.5), accuracy: 1)
        XCTAssertEqual(ed.undoLabel, L("輝度を透明度に変換"))
        ed.undo()
        XCTAssertTrue(px(10, 10) == (255, 255, 255, 255))
        XCTAssertTrue(px(150, 50) == (255, 0, 0, 255))
    }

    func testLumaToAlphaRespectsSelection() {
        let (ed, id) = editorWithScan()
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 200), transform: nil), op: .replace)
        ed.lumaToAlpha()
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(10, 10).3, 0)
        XCTAssertTrue(ed.doc.node(id)!.tiles.pixel(120, 10) == (255, 255, 255, 255), "選択範囲の外は変えない")
    }

    func testLumaToAlphaSkipsLockedAlpha() {
        let (ed, id) = editorWithScan()
        ed.setLayerProperty(id, label: "lock") { $0.lockAlpha = true }
        ed.lumaToAlpha()
        XCTAssertTrue(ed.doc.node(id)!.tiles.pixel(10, 10) == (255, 255, 255, 255))
    }

    func testAgentLumaToAlpha() throws {
        let (ed, id) = editorWithScan()
        _ = try AgentToolbox(editor: ed).call("luma_to_alpha", [:])
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(10, 10).3, 0)
    }

    // MARK: - 全体を塗りつぶし

    func testFillWholeLayerAndSelection() {
        let ed = Editor(width: 300, height: 200)
        let id = ed.activeLayerID!
        ed.mainColor = SIMD3(0, 0, 1)
        ed.fillSelection()
        XCTAssertTrue(ed.doc.node(id)!.tiles.pixel(0, 0) == (0, 0, 255, 255))
        XCTAssertTrue(ed.doc.node(id)!.tiles.pixel(299, 199) == (0, 0, 255, 255))
        ed.undo()
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(150, 100).3, 0, "取り消し 1 回で戻る")

        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 200), transform: nil), op: .replace)
        ed.fillSelection()
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(50, 100).3, 255)
        XCTAssertEqual(ed.doc.node(id)!.tiles.pixel(150, 100).3, 0, "選択範囲の外は塗らない")
    }
}

final class PaletteTests: XCTestCase {
    func testAddRemoveReplace() {
        let ed = Editor(width: 10, height: 10)
        let n = ed.palette.count
        XCTAssertGreaterThan(n, 0)
        ed.addToPalette(SIMD3(0.5, 0.25, 0.75))
        ed.addToPalette(SIMD3(0.5, 0.25, 0.75))
        XCTAssertEqual(ed.palette.count, n + 1, "同じ色は足さない")
        ed.replacePaletteColor(at: n, with: SIMD3(1, 0, 0))
        XCTAssertEqual(AgentToolbox.hex(ed.palette[n]), "#FF0000")
        ed.removeFromPalette(at: n)
        ed.removeFromPalette(at: 999)
        XCTAssertEqual(ed.palette.count, n)
    }

    func testAgentEditPalette() throws {
        let ed = Editor(width: 10, height: 10)
        ed.palette = []
        let tb = AgentToolbox(editor: ed)
        _ = try tb.call("edit_palette", ["add": ["#112233", "#445566", "#112233"]])
        XCTAssertEqual(ed.palette.map(AgentToolbox.hex), ["#112233", "#445566"])
        _ = try tb.call("edit_palette", ["remove": ["#112233"]])
        XCTAssertEqual(ed.palette.map(AgentToolbox.hex), ["#445566"])
        XCTAssertThrowsError(try tb.call("edit_palette", ["add": ["red"]]))
    }
}
