import CoreGraphics
import XCTest
@testable import NanopicCore

/// 表示を見えている所だけ・倍率に合った細かさで持つ計算
final class DisplayTilingTests: XCTestCase {
    func testLevels() {
        XCTAssertEqual(DisplayTiling.overviewLevel(width: 1920, height: 1080), 0, "小さい原稿は等倍で全部持つ")
        XCTAssertEqual(DisplayTiling.overviewLevel(width: 6071, height: 8598), 3, "600dpi の B4 は 1/8 で全体を持つ")
        XCTAssertEqual(DisplayTiling.level(canvasPixelsPerScreenPixel: 0.5, overview: 3), 0)
        XCTAssertEqual(DisplayTiling.level(canvasPixelsPerScreenPixel: 1.9, overview: 3), 0)
        XCTAssertEqual(DisplayTiling.level(canvasPixelsPerScreenPixel: 2, overview: 3), 1)
        XCTAssertEqual(DisplayTiling.level(canvasPixelsPerScreenPixel: 5, overview: 3), 2)
        XCTAssertEqual(DisplayTiling.level(canvasPixelsPerScreenPixel: 40, overview: 3), 3, "全体の段より粗くはしない")
    }

    func testVisibleKeys() {
        // 2 倍に拡大して (1000, 2000) あたりを見ている
        let t = CGAffineTransform(translationX: -2000, y: -4000).scaledBy(x: 2, y: 2)
        let r = DisplayTiling.visibleCanvasRect(viewSize: CGSize(width: 1200, height: 800), canvasToView: t)
        XCTAssertEqual(r.minX, 998)
        XCTAssertEqual(r.maxX, 1602)
        let keys = DisplayTiling.keys(level: 0, covering: r, docWidth: 6071, docHeight: 8598)
        XCTAssertEqual(Set(keys.map(\.x)), [1, 2, 3])
        XCTAssertEqual(Set(keys.map(\.y)), [3, 4])
        // 600dpi の B4 でも、見えている所は数枚だけ
        let all = DisplayTiling.keys(level: 0, covering: IntRect(x: 0, y: 0, width: 6071, height: 8598), docWidth: 6071, docHeight: 8598)
        XCTAssertEqual(all.count, 12 * 17)
        XCTAssertTrue(DisplayTiling.keys(level: 0, covering: IntRect(x: -500, y: -500, width: 100, height: 100), docWidth: 100, docHeight: 100).isEmpty)
    }

    func testPiecesAndAlign() {
        let r = DisplayTiling.align(IntRect(x: 13, y: 7, width: 10, height: 3), level: 3)
        XCTAssertEqual(r, IntRect(minX: 8, minY: 0, maxX: 24, maxY: 16))
        let pieces = DisplayTiling.pieces(IntRect(x: 1000, y: 0, width: 5000, height: 2100))
        XCTAssertEqual(pieces.count, 3 * 2)
        XCTAssertEqual(pieces.reduce(0) { $0 + $1.width * $1.height }, 5000 * 2100, "重ならず全部を覆う")
        XCTAssertTrue(pieces.allSatisfy { $0.width <= 2048 && $0.height <= 2048 })
    }

    /// 粗い段のかたまりは、2^level 四方の平均（premultiplied のまま）
    func testDownsample() throws {
        let region = IntRect(x: 1024, y: 0, width: 8, height: 4)
        var src = [UInt8](repeating: 0, count: 8 * 4 * 4)
        for y in 0..<4 {
            for x in 0..<8 where (x + y) % 2 == 0 {
                let o = (y * 8 + x) * 4
                src[o] = 200; src[o + 3] = 255
            }
        }
        // 段 1: かたまり (1, 0) は x = 1024 から
        let key = DisplayChunkKey(level: 1, x: 1, y: 0)
        let d = try XCTUnwrap(src.withUnsafeBufferPointer { DisplayTiling.downsample($0.baseAddress!, region: region, into: key) })
        XCTAssertEqual(d.texels, IntRect(x: 0, y: 0, width: 4, height: 2))
        XCTAssertEqual(d.pixels[0], 100)
        XCTAssertEqual(d.pixels[3], 128)
        // 等倍の段・重ならないかたまりには書かない
        XCTAssertNil(src.withUnsafeBufferPointer { DisplayTiling.downsample($0.baseAddress!, region: region, into: DisplayChunkKey(level: 0, x: 0, y: 0)) })
    }

    /// 片だけを合成しても、全体を合成したのと同じ画素になる
    func testCompositeIntoPiece() {
        let ed = Editor(width: 300, height: 200)
        ed.addLayer(name: "a")
        ed.mainColor = SIMD3(1, 0, 0)
        ed.select(path: CGPath(ellipseIn: CGRect(x: 40, y: 30, width: 200, height: 120), transform: nil), op: .replace)
        ed.fillSelection()
        let full = Compositor.compositeFull(ed.doc)
        let piece = IntRect(x: 128, y: 64, width: 100, height: 70)
        var buf = [UInt8](repeating: 0, count: piece.width * piece.height * 4)
        buf.withUnsafeMutableBufferPointer {
            Compositor.composite(ed.doc, rect: piece, into: $0.baseAddress!, bufferWidth: piece.width, bufferOrigin: (piece.minX, piece.minY))
        }
        for y in piece.minY..<piece.maxY {
            for x in piece.minX..<piece.maxX {
                let a = (y * 300 + x) * 4, b = ((y - piece.minY) * piece.width + (x - piece.minX)) * 4
                if full[a..<a + 4] != buf[b..<b + 4] { return XCTFail("(\(x), \(y))") }
            }
        }
    }
}
