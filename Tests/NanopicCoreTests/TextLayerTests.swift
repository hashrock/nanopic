import XCTest
@testable import NanopicCore

/// 文字レイヤー（docs/text-layers.md）
final class TextLayerTests: XCTestCase {
    func content(_ s: String = "文字 Ab", vertical: Bool = false, x: Double = 10, y: Double = 10) -> TextContent {
        TextContent(string: s, settings: TextSettings(size: 24, vertical: vertical), color: SIMD3(1, 0, 0), origin: CGPoint(x: x, y: y))
    }

    func textNode(_ ed: Editor) -> LayerNode? {
        var found: LayerNode?
        ed.doc.forEachNode { if $0.text != nil { found = $0 } }
        return found
    }

    func testAddEditUndo() throws {
        let ed = Editor(width: 200, height: 100)
        let id = try XCTUnwrap(ed.addTextLayer(content()))
        let node = try XCTUnwrap(ed.doc.node(id))
        XCTAssertEqual(node.name, "文字 Ab")
        XCTAssertEqual(ed.activeLayerID, id)
        let b1 = try XCTUnwrap(node.tiles.contentBounds())
        XCTAssertGreaterThan(b1.width, 20)

        var c = content("もっと長い文字列です")
        c.size = 30
        ed.setText(c, layerID: id)
        XCTAssertEqual(ed.doc.node(id)?.text, c)
        XCTAssertEqual(ed.doc.node(id)?.name, "もっと長い文字列です", "名前が文字の頭のままなら合わせる")
        XCTAssertGreaterThan(try XCTUnwrap(ed.doc.node(id)?.tiles.contentBounds()).width, b1.width)
        ed.undo()
        XCTAssertEqual(ed.doc.node(id)?.text, content())
        XCTAssertNil(ed.addTextLayer(content("  \n ")), "空の文字は足さない")
    }

    /// 画素に手を入れるとラスタライズになり、取り消すと文字に戻る
    func testPaintingRasterizes() throws {
        let ed = Editor(width: 200, height: 100)
        let id = try XCTUnwrap(ed.addTextLayer(content()))
        ed.fillSelection()
        XCTAssertNil(ed.doc.node(id)?.text)
        ed.undo()
        XCTAssertNotNil(ed.doc.node(id)?.text)
        ed.rasterizeText(id)
        XCTAssertNil(ed.doc.node(id)?.text)
    }

    /// 平行移動は文字のまま基準点を動かす。拡大はラスタライズ
    func testMoveKeepsText() throws {
        let ed = Editor(width: 200, height: 100)
        let id = try XCTUnwrap(ed.addTextLayer(content()))
        let before = try XCTUnwrap(ed.doc.node(id)?.tiles.contentBounds())
        XCTAssertTrue(ed.beginTransform())
        var p = TransformParams()
        p.tx = 30; p.ty = 5
        ed.updateTransform(p)
        ed.commitTransform()
        XCTAssertEqual(ed.doc.node(id)?.text?.x, 40)
        XCTAssertEqual(ed.doc.node(id)?.text?.y, 15)
        let after = try XCTUnwrap(ed.doc.node(id)?.tiles.contentBounds())
        XCTAssertEqual(after.minX - before.minX, 30)

        XCTAssertTrue(ed.beginTransform())
        p = TransformParams()
        p.sx = 2
        ed.updateTransform(p)
        ed.commitTransform()
        XCTAssertNil(ed.doc.node(id)?.text)
    }

    func testHitTest() throws {
        let ed = Editor(width: 200, height: 100)
        let id = try XCTUnwrap(ed.addTextLayer(content()))
        let b = try XCTUnwrap(ed.doc.node(id)?.tiles.contentBounds())
        XCTAssertEqual(ed.textLayer(at: CGPoint(x: b.minX + 2, y: b.minY + 2)), id)
        XCTAssertNil(ed.textLayer(at: CGPoint(x: 190, y: 90)))
    }

    /// 縦書きは列が下へ伸び、基準点（右上）より左に描く。改行で左の列へ
    func testVerticalLayout() throws {
        let (_, one) = TextRasterizer.mask(content("縦書きの文字", vertical: true, x: 150, y: 10))
        XCTAssertGreaterThan(one.height, one.width * 3)
        XCTAssertLessThanOrEqual(one.maxX, 151)
        XCTAssertGreaterThanOrEqual(one.minY, 8)
        let (_, two) = TextRasterizer.mask(content("縦書きの文字\n二列目", vertical: true, x: 150, y: 10))
        XCTAssertGreaterThan(two.width, one.width + 15)
        XCTAssertEqual(two.maxX, one.maxX, accuracy: 2)
    }

    /// PSD には画素と nTxt を書き、横書きは Photoshop の文字（TySh）も書く。縦書きは TySh を書かない
    func testPSDRoundTrip() throws {
        let ed = Editor(width: 200, height: 160)
        let h = try XCTUnwrap(ed.addTextLayer(content()))
        let v = try XCTUnwrap(ed.addTextLayer(content("縦", vertical: true, x: 190)))
        let hText = ed.doc.node(h)?.text, vText = ed.doc.node(v)?.text
        ed.prepareForSave()
        let data = try PSD.write(ed.doc)
        let bytes = [UInt8](data)
        func count(_ s: String) -> Int {
            let k = Array(s.utf8)
            return (0...(bytes.count - k.count)).filter { Array(bytes[$0..<$0 + k.count]) == k }.count
        }
        XCTAssertEqual(count("8BIMnTxt"), 2)
        XCTAssertEqual(count("8BIMTySh"), 1)
        let back = try PSD.read(data)
        var texts: [TextContent] = []
        back.forEachNode { if let t = $0.text { texts.append(t) } }
        XCTAssertEqual(texts, [hText, vText].compactMap { $0 })
        var pixels = 0
        back.forEachNode { if $0.text != nil, $0.tiles.contentBounds() != nil { pixels += 1 } }
        XCTAssertEqual(pixels, 2, "画素も一緒に書く")
    }

    /// 壊れた nTxt は読み飛ばして、画素のレイヤーとして開く
    func testBrokenTextBlockOpensAsPixels() throws {
        let ed = Editor(width: 100, height: 60)
        ed.addTextLayer(content())
        ed.prepareForSave()
        var bytes = [UInt8](try PSD.write(ed.doc))
        let key = Array("8BIMnTxt".utf8)
        let at = try XCTUnwrap((0...(bytes.count - key.count)).first { Array(bytes[$0..<$0 + key.count]) == key })
        bytes[at + 16] = UInt8(ascii: "#") // JSON の頭（長さの u32 のあと）を壊す
        let back = try PSD.read(Data(bytes))
        var n = 0
        back.forEachNode { if $0.text != nil { n += 1 } }
        XCTAssertEqual(n, 0)
    }

    func testTySh() {
        var t = content("A(b)\\c")
        t.size = 40
        let b = PSDTypeTool.tySh(t, dpi: 144)
        XCTAssertEqual(Array(b.prefix(2)), [0, 1])
        let ed = PSDTypeTool.engineData(t, pointSize: 20)
        let s = String(decoding: ed, as: UTF8.self)
        XCTAssertTrue(s.contains("/FontSize 20.0"))
        XCTAssertTrue(s.contains("/RunLengthArray [ 7 ]"), "文字数 + 最後の \\r")
        XCTAssertTrue(s.contains("/Values [ 1.0 1.0 0.0 0.0 ]"))
        // 文字列の中の ( ) \ は前に \ を置く
        XCTAssertTrue(ed.contains(subsequence: [0x00, 0x5C, 0x28]))
        // システムのフォント（fontFamily が空）は、ほかのアプリで見つかる名前に置き換える
        XCTAssertTrue(ed.contains(subsequence: Array("HiraginoSans-W3".utf16).flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }))
        XCTAssertEqual(PSDTypeTool.float(0.8), ".8")
        XCTAssertEqual(PSDTypeTool.float(0), "0.0")
        XCTAssertEqual(PSDTypeTool.float(12), "12.0")
        XCTAssertEqual(PSDTypeTool.float(0.583), ".583")
    }

    /// 前の版の設定（vertical がない）も読める
    func testOldSettingsDecode() throws {
        let s = try JSONDecoder().decode(TextSettings.self, from: Data(#"{"fontFamily":"","size":30,"antialias":false}"#.utf8))
        XCTAssertEqual(s, TextSettings(size: 30, antialias: false))
    }

    /// キャンバスの大きさを変えても文字の位置は合う。回転はラスタライズ
    func testCanvasOps() throws {
        let ed = Editor(width: 200, height: 100)
        let id = try XCTUnwrap(ed.addTextLayer(content()))
        ed.resizeCanvas(width: 300, height: 200, originX: -50, originY: -20)
        XCTAssertEqual(ed.doc.node(id)?.text?.x, 60)
        XCTAssertEqual(ed.doc.node(id)?.text?.y, 30)
        ed.rotateCanvas90(clockwise: true)
        XCTAssertNil(ed.doc.node(id)?.text)
    }
}

private extension Array where Element == UInt8 {
    func contains(subsequence s: [UInt8]) -> Bool {
        guard s.count <= count else { return false }
        return (0...(count - s.count)).contains { Array(self[$0..<$0 + s.count]) == s }
    }
}
