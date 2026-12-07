import XCTest
@testable import NanopicCore

/// タイルを詰めて持つ（600dpi の原稿でメモリが足りるように）
final class TilePackingTests: XCTestCase {
    private func tile(_ f: (Int) -> (UInt8, UInt8, UInt8, UInt8)) -> Tile {
        let t = Tile(gen: 0)
        for i in 0..<kTilePixelCount {
            let p = f(i)
            t.pixels[i * 4] = p.0; t.pixels[i * 4 + 1] = p.1; t.pixels[i * 4 + 2] = p.2; t.pixels[i * 4 + 3] = p.3
        }
        return t
    }

    private func same(_ a: Tile, _ b: Tile, file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<kTilePixelCount where a.pixel(i) != b.pixel(i) {
            XCTFail("画素 \(i): \(a.pixel(i)) と \(b.pixel(i))", file: file, line: line)
            return
        }
    }

    func testPackFormats() throws {
        let ink = tile { i in (0, 0, 0, UInt8(i % 256)) }
        let p1 = try XCTUnwrap(ink.packed())
        XCTAssertEqual(p1.format, .ink)
        XCTAssertEqual(p1.byteCount, kTilePixelCount)
        same(ink, p1)

        // 白の修正を含む線（明るさは不透明度以下の premultiplied）
        let gray = tile { i in let a = UInt8(i % 256); let v = i % 3 == 0 ? a : 0; return (v, v, v, a) }
        let p2 = try XCTUnwrap(gray.packed())
        XCTAssertEqual(p2.format, .gray)
        XCTAssertEqual(p2.byteCount, kTilePixelCount * 2)
        same(gray, p2)

        let white = tile { _ in (255, 255, 255, 255) }
        let p3 = try XCTUnwrap(white.packed())
        XCTAssertEqual(p3.format, .solid)
        XCTAssertEqual(p3.byteCount, 4)
        same(white, p3)

        let color = tile { i in (UInt8(i % 200), 0, 0, 255) }
        XCTAssertNil(color.packed(), "色のあるタイルはそのまま")
        XCTAssertNil(p3.packed())
    }

    /// 詰めたタイルに描くと RGBA に広げ、描き終えるとまた詰める。取り消しで元に戻る
    func testPaintOnPackedTiles() throws {
        let ed = Editor(width: 300, height: 300)
        let paper = try XCTUnwrap(ed.doc.layers.first)
        XCTAssertTrue(paper.tiles.tiles.values.allSatisfy { $0.format != .rgba }, "用紙は詰めてある")
        XCTAssertLessThan(paper.tiles.byteCount, 300 * 300 * 4 / 2, "端のタイル（外は透明）だけ 2 バイト")
        ed.addLayer(name: "線")
        let id = try XCTUnwrap(ed.activeLayerID)
        ed.mainColor = SIMD3(0, 0, 0)
        ed.select(path: CGPath(rect: CGRect(x: 10, y: 10, width: 200, height: 100), transform: nil), op: .replace)
        ed.fillSelection()
        ed.deselect()
        var l = try XCTUnwrap(ed.doc.node(id))
        XCTAssertTrue(l.tiles.tiles.values.allSatisfy { $0.format == .ink || $0.format == .solid }, "黒だけなら 1 バイト")
        XCTAssertEqual(l.tiles.pixel(50, 50).3, 255)
        // 詰めたタイルの上に赤を描く
        ed.mainColor = SIMD3(1, 0, 0)
        ed.select(path: CGPath(rect: CGRect(x: 40, y: 40, width: 20, height: 20), transform: nil), op: .replace)
        ed.fillSelection()
        ed.deselect()
        l = try XCTUnwrap(ed.doc.node(id))
        XCTAssertEqual(l.tiles.pixel(50, 50).0, 255)
        XCTAssertEqual(l.tiles.pixel(100, 50).0, 0)
        // 選択の解除・塗り・選択を取り消す
        ed.undo(); ed.undo(); ed.undo()
        l = try XCTUnwrap(ed.doc.node(id))
        XCTAssertEqual(l.tiles.pixel(50, 50).0, 0)
        XCTAssertEqual(l.tiles.pixel(50, 50).3, 255)
    }

    /// グレーのレイヤー: 描いた色は濃淡になり、2 バイト以下で持つ。PSD に印が残る
    func testGrayscaleLayer() throws {
        let ed = Editor(width: 200, height: 200)
        ed.addLayer(name: "グレー")
        let id = try XCTUnwrap(ed.activeLayerID)
        ed.mainColor = SIMD3(1, 0, 0)
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 100), transform: nil), op: .replace)
        ed.fillSelection()
        XCTAssertFalse(try XCTUnwrap(ed.doc.node(id)).tiles.isGrayscale)
        ed.setLayerGrayscale(id, true)
        var l = try XCTUnwrap(ed.doc.node(id))
        XCTAssertTrue(l.grayscale)
        XCTAssertTrue(l.tiles.isGrayscale)
        let p = l.tiles.pixel(10, 10)
        XCTAssertEqual(Int(p.0), 76, accuracy: 1, "赤の明るさ")
        XCTAssertEqual(p.0, p.1)
        // グレーのレイヤーに色で描いても濃淡になる
        ed.mainColor = SIMD3(0, 0, 1)
        ed.select(path: CGPath(rect: CGRect(x: 120, y: 120, width: 30, height: 30), transform: nil), op: .replace)
        ed.fillSelection()
        l = try XCTUnwrap(ed.doc.node(id))
        XCTAssertTrue(l.tiles.tiles.values.allSatisfy { $0.format != .rgba })
        XCTAssertEqual(Int(l.tiles.pixel(130, 130).0), 29, accuracy: 1)
        XCTAssertEqual(ed.paintColor.x, ed.paintColor.z)

        let back = try PSD.read(try PSD.write(ed.doc))
        XCTAssertEqual(back.layers.first { $0.name == "グレー" }?.grayscale, true)
        XCTAssertEqual(back.layers.first { $0.name == "用紙" }?.grayscale, false)

        for _ in 0..<4 where ed.doc.node(id)?.grayscale == true { ed.undo() }
        XCTAssertEqual(ed.doc.node(id)?.grayscale, false)
        XCTAssertEqual(ed.doc.node(id)?.tiles.pixel(10, 10).0, 255, "色が戻る")
    }

    /// 1 タイルを丸ごと塗った色（1 色に詰めたタイル）も、グレーにすると濃淡になる（形式検証で見つかった）
    func testGrayscaleSolidTile() throws {
        let ed = Editor(width: 256, height: 256)
        ed.addLayer(name: "全面")
        let id = try XCTUnwrap(ed.activeLayerID)
        ed.mainColor = SIMD3(1, 0, 0)
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 128, height: 128), transform: nil), op: .replace)
        ed.fillSelection()
        ed.deselect()
        XCTAssertEqual(ed.doc.node(id)?.tiles[TileKey(x: 0, y: 0)]?.format, .solid)
        ed.setLayerGrayscale(id, true)
        let p = try XCTUnwrap(ed.doc.node(id)).tiles.pixel(64, 64)
        XCTAssertEqual(p.0, p.1)
        XCTAssertEqual(p.1, p.2)
        XCTAssertEqual(Int(p.0), 76, accuracy: 1)
        XCTAssertTrue(try XCTUnwrap(ed.doc.node(id)).tiles.isGrayscale)
        // グレーのレイヤーに 1 タイル丸ごと色で塗っても濃淡
        ed.mainColor = SIMD3(0, 0, 1)
        ed.select(path: CGPath(rect: CGRect(x: 128, y: 128, width: 128, height: 128), transform: nil), op: .replace)
        ed.fillSelection()
        XCTAssertTrue(try XCTUnwrap(ed.doc.node(id)).tiles.isGrayscale)
        for t in [Tile(solid: (255, 0, 0, 255), gen: 0), Tile(solid: (0, 0, 0, 128), gen: 0)] {
            let g = t.grayscaled()
            XCTAssertEqual(g.pixel(0).0, g.pixel(0).2)
            XCTAssertEqual(g.pixel(0).3, t.pixel(0).3)
        }
    }

    /// グレーの印のある PSD に色が入っていても（ほかのアプリで足された）、開くと濃淡にそろう
    func testGrayscaleLayerFromPSDWithColor() throws {
        let ed = Editor(width: 128, height: 128)
        ed.addLayer(name: "色を足された")
        let id = try XCTUnwrap(ed.activeLayerID)
        ed.mainColor = SIMD3(1, 0, 0)
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 50, height: 50), transform: nil), op: .replace)
        ed.fillSelection()
        var doc = ed.doc
        doc.modify(id) { $0.grayscale = true }
        let back = try PSD.read(try PSD.write(doc))
        let l = try XCTUnwrap(back.layers.first { $0.name == "色を足された" })
        XCTAssertTrue(l.grayscale)
        XCTAssertTrue(l.tiles.isGrayscale)
    }

    /// 色のあるレイヤーをグレーのレイヤーへ結合しても濃淡になる（形式検証で見つかった）
    func testMergeIntoGrayscaleLayer() throws {
        let ed = Editor(width: 200, height: 150)
        let lower = try XCTUnwrap(ed.activeLayerID)
        ed.setLayerGrayscale(lower, true)
        ed.addLayer(name: "色")
        ed.mainColor = SIMD3(0.9, 0.2, 0.1)
        ed.select(path: CGPath(ellipseIn: CGRect(x: 10, y: 10, width: 150, height: 120), transform: nil), op: .replace)
        ed.fillSelection()
        ed.deselect()
        let full = Compositor.compositeFull(ed.doc)
        ed.mergeDown()
        let l = try XCTUnwrap(ed.doc.node(lower))
        XCTAssertTrue(l.grayscale)
        XCTAssertTrue(l.tiles.isGrayscale)
        XCTAssertTrue(l.tiles.tiles.values.allSatisfy { $0.format != .rgba })
        _ = full
    }

    /// タイルごとの合成は、原稿全体の合成と同じ画素
    func testCompositeTilesMatchesFull() throws {
        let ed = Editor(width: 300, height: 170)
        ed.addLayer(name: "a")
        ed.mainColor = SIMD3(0.2, 0.7, 0.4)
        ed.select(path: CGPath(ellipseIn: CGRect(x: 30, y: 20, width: 250, height: 140), transform: nil), op: .replace)
        ed.fillSelection()
        let map = Compositor.compositeTiles(ed.doc, gen: 0)
        XCTAssertEqual(map.toBuffer(width: 300, height: 170), Compositor.compositeFull(ed.doc))
    }

    /// 600dpi の B4 でも、白い用紙と黒の線の原稿は小さく持てる
    func testMangaPageMemory() throws {
        let w = 6071, h = 8598
        let paper = TileMap.filled(width: w, height: h, rgba: (255, 255, 255, 255), gen: 0)
        XCTAssertLessThan(paper.byteCount, 5_000_000, "白い用紙（そのままなら 209MB。端のタイルだけ 2 バイト）")
    }
}
