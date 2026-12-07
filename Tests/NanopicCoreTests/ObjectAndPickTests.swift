import XCTest
@testable import NanopicCore

/// ⌘⇧+クリックのレイヤー選択、オブジェクト選択での文字レイヤーの移動、ブラシの見本
final class ObjectAndPickTests: XCTestCase {
    func testLayerAtPixel() throws {
        let ed = Editor(width: 100, height: 100)
        let paper = try XCTUnwrap(ed.doc.layers.first?.id)
        ed.addLayer(name: "下")
        let lower = try XCTUnwrap(ed.activeLayerID)
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 60, height: 60), transform: nil), op: .replace)
        ed.fillSelection()
        ed.addLayer(name: "上")
        let upper = try XCTUnwrap(ed.activeLayerID)
        ed.select(path: CGPath(rect: CGRect(x: 40, y: 40, width: 60, height: 60), transform: nil), op: .replace)
        ed.fillSelection()
        ed.deselect()
        XCTAssertEqual(ed.layer(atPixel: CGPoint(x: 50, y: 50)), upper, "重なっていれば上")
        XCTAssertEqual(ed.layer(atPixel: CGPoint(x: 10, y: 10)), lower)
        XCTAssertEqual(ed.layer(atPixel: CGPoint(x: 90, y: 10)), paper, "何もなければ用紙")
        ed.setLayerUIState(upper) { $0.visible = false }
        XCTAssertEqual(ed.layer(atPixel: CGPoint(x: 50, y: 50)), lower, "見えていないレイヤーは飛ばす")
        ed.setLayerUIState(lower) { $0.opacity = 0.05 }
        XCTAssertEqual(ed.layer(atPixel: CGPoint(x: 10, y: 10)), paper, "ほとんど透明なら飛ばす")
        XCTAssertNil(ed.layer(atPixel: CGPoint(x: -5, y: 10)))
    }

    /// ドラッグで動かしても文字のまま。動かし終えるまでを取り消し 1 回分にする
    func testObjectMove() throws {
        let ed = Editor(width: 200, height: 100)
        let id = try XCTUnwrap(ed.addTextLayer(TextContent(string: "文字", settings: TextSettings(size: 20),
                                                            color: SIMD3(0, 0, 0), origin: CGPoint(x: 10, y: 10))))
        XCTAssertTrue(ed.beginObjectMove(id))
        ed.moveObject(by: CGPoint(x: 5, y: 2))
        ed.moveObject(by: CGPoint(x: 30, y: 20.4))
        ed.endObjectMove()
        XCTAssertEqual(ed.doc.node(id)?.text?.origin, CGPoint(x: 40, y: 30))
        ed.undo()
        XCTAssertEqual(ed.doc.node(id)?.text?.origin, CGPoint(x: 10, y: 10), "ドラッグ 1 回が取り消し 1 回")
        ed.nudgeText(id, by: CGPoint(x: 1, y: 0))
        ed.nudgeText(id, by: CGPoint(x: 1, y: 0))
        XCTAssertEqual(ed.doc.node(id)?.text?.x, 12)
        ed.undo()
        XCTAssertEqual(ed.doc.node(id)?.text?.x, 10, "続けて押した矢印は取り消し 1 回")
    }

    func testBrushPreview() throws {
        let ed = Editor(width: 10, height: 10)
        let b = ed.currentBrush
        let r = try XCTUnwrap(BrushPreview.stroke(b, eraser: false, source: ed, width: 200, height: 80, color: SIMD3(0, 0, 0)))
        XCTAssertEqual([r.image.width, r.image.height], [200, 80])
        XCTAssertEqual(r.scale, 1)
        var big = b
        big.size = 400
        XCTAssertEqual(try XCTUnwrap(BrushPreview.stroke(big, eraser: false, source: ed, width: 200, height: 80, color: SIMD3(0, 0, 0))).scale,
                       0.11, accuracy: 0.001)
        // 筆圧で太さが変わるブラシは、筆圧 0 で最小サイズ、1 で 100%
        var p = b
        p.sizePressure = true
        p.minSizeRatio = 0.2
        XCTAssertEqual(BrushPreview.pressureResponse(p, pressure: 0).size, 0.2, accuracy: 1e-6)
        XCTAssertEqual(BrushPreview.pressureResponse(p, pressure: 1).size, 1, accuracy: 1e-9)
        p.sizePressure = false
        XCTAssertEqual(BrushPreview.pressureResponse(p, pressure: 0).size, 1)
    }
}
