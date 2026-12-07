import CoreGraphics
import XCTest
@testable import NanopicCore

/// バケツ塗りの参照をタイルごとに読んでも、原稿全体の参照画像から求めたのと同じ範囲になる
final class FillMemoryTests: XCTestCase {
    func testTileSourceMatchesFullReference() throws {
        // 端のタイルが半端な大きさ
        let ed = Editor(width: 300, height: 211)
        ed.mainColor = SIMD3(0, 0, 0)
        for r in [CGRect(x: 20, y: 20, width: 250, height: 4), CGRect(x: 20, y: 20, width: 4, height: 170),
                  CGRect(x: 20, y: 186, width: 250, height: 4), CGRect(x: 266, y: 20, width: 4, height: 150)] {
            ed.select(path: CGPath(rect: r, transform: nil), op: .replace)
            ed.fillSelection()
        }
        ed.addLayer(name: "上")
        ed.mainColor = SIMD3(0.8, 0.3, 0.2)
        ed.select(path: CGPath(ellipseIn: CGRect(x: 100, y: 60, width: 180, height: 140), transform: nil), op: .replace)
        ed.fillSelection()
        ed.deselect()
        let paperID = try XCTUnwrap(ed.doc.layers.first?.id)
        ed.setLayerUIState(paperID) { $0.isReference = true }
        let w = ed.doc.width, h = ed.doc.height
        func full(_ ref: FillReference) -> [UInt8] {
            switch ref {
            case .currentLayer: return ed.doc.activeLayer!.tiles.toBuffer(width: w, height: h)
            case .allLayers: return Compositor.compositeFull(ed.doc)
            case .referenceLayers:
                var o = CompositeOptions()
                o.referenceOnly = true
                return Compositor.compositeFull(ed.doc, options: o)
            }
        }
        var compared = 0
        for ref in FillReference.allCases {
            let buf = full(ref)
            for (sx, sy) in [(5, 5), (150, 100), (299, 210), (268, 100), (200, 150)] {
                for (tol, contiguous, gap) in [(Float(0.1), true, 0), (0.5, true, 0), (0.1, false, 0), (0.1, true, 3)] {
                    let a = buf.withUnsafeBufferPointer {
                        FloodFill.mask(reference: $0.baseAddress!, width: w, height: h, seedX: sx, seedY: sy,
                                       tolerance: tol, contiguous: contiguous, gapClose: gap)
                    }
                    let b = FloodFill.mask(source: ed.fillSource(ref), width: w, height: h, seedX: sx, seedY: sy,
                                           tolerance: tol, contiguous: contiguous, gapClose: gap)
                    XCTAssertEqual(a.bounds, b.bounds, "\(ref) (\(sx), \(sy)) \(tol) \(contiguous) \(gap)")
                    XCTAssertTrue(a.mask == b.mask, "\(ref) (\(sx), \(sy)) \(tol) \(contiguous) \(gap)")
                    compared += 1
                }
            }
        }
        XCTAssertEqual(compared, 3 * 5 * 4)
    }
}

/// 取り消しの記録は、回数だけでなく大きさでも上限を決める
final class UndoMemoryTests: XCTestCase {
    private func fillAll(_ ed: Editor, _ c: SIMD3<Float>) {
        ed.mainColor = c
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: ed.doc.width, height: ed.doc.height), transform: nil), op: .replace)
        ed.fillSelection()
    }

    func testTrimsByBytes() throws {
        let ed = Editor(width: 512, height: 512)
        ed.addLayer(name: "色")
        // 色のある模様（詰められない）を全面に: 1 回 1MB
        ed.maxUndoBytes = 3 << 20
        for i in 0..<10 {
            ed.mainColor = SIMD3(Float(i) / 10, 0.5, 0.2)
            ed.select(path: CGPath(ellipseIn: CGRect(x: -10, y: -10, width: 532, height: 532), transform: nil), op: .replace)
            ed.fillSelection()
            // 操作を終えたあとも上限を守る（記録を足すときだけ捨てていると、直前の操作の分だけ超えた。形式検証で見つかった）
            XCTAssertTrue(ed.undoMemoryBytes <= ed.maxUndoBytes || ed.undoCount == 1, "\(i): \(ed.undoMemoryBytes)")
        }
        // 古いものは捨てたが、最近の操作は取り消せる
        XCTAssertLessThan(ed.undoCount, 20)
        let before = ed.doc.activeLayer!.tiles.pixel(256, 256)
        ed.undo()
        ed.undo()
        XCTAssertNotEqual(ed.doc.activeLayer!.tiles.pixel(256, 256).0, before.0)
    }

    /// 小さい操作をたくさんしても、回数の上限まで残る（共有しているタイルは数えない。選択範囲は 1 回ごとに原稿の大きさ）
    func testSmallEditsKeepCount() {
        let ed = Editor(width: 512, height: 512)
        ed.addLayer(name: "線")
        ed.maxUndoBytes = 32 << 20
        fillAll(ed, SIMD3(0.3, 0.6, 0.9))
        for i in 0..<40 {
            ed.mainColor = SIMD3(1, 0, 0)
            ed.select(path: CGPath(rect: CGRect(x: i * 10, y: 5, width: 4, height: 4), transform: nil), op: .replace)
            ed.fillSelection()
        }
        XCTAssertEqual(ed.undoCount, ed.maxUndo)
    }

    /// 最後の 1 つは、上限より大きくても残す
    func testKeepsLastEntry() {
        let ed = Editor(width: 256, height: 256)
        ed.maxUndoBytes = 1
        fillAll(ed, SIMD3(0.3, 0.6, 0.9))
        fillAll(ed, SIMD3(0.9, 0.6, 0.3))
        XCTAssertGreaterThanOrEqual(ed.undoCount, 1)
        XCTAssertTrue(ed.canUndo)
    }
}
