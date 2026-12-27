import XCTest
@testable import NanopicCore

final class EditorTests: XCTestCase {
    /// 単色で矩形を塗ったレイヤーを作る
    func layer(_ name: String, w: Int, h: Int, rect: IntRect, rgba: (UInt8, UInt8, UInt8, UInt8)) -> LayerNode {
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        for y in rect.minY..<rect.maxY {
            for x in rect.minX..<rect.maxX {
                let o = (y * w + x) * 4
                buf[o] = rgba.0; buf[o + 1] = rgba.1; buf[o + 2] = rgba.2; buf[o + 3] = rgba.3
            }
        }
        var n = LayerNode(name: name)
        n.tiles = buf.withUnsafeBufferPointer { TileMap.from(buffer: $0.baseAddress!, width: w, height: h, gen: 0) }
        return n
    }

    func px(_ buf: [UInt8], _ w: Int, _ x: Int, _ y: Int) -> [Int] {
        let o = (y * w + x) * 4
        return [Int(buf[o]), Int(buf[o + 1]), Int(buf[o + 2]), Int(buf[o + 3])]
    }

    func testNormalAndMultiply() {
        var doc = DocumentState(width: 300, height: 200)
        let bg = layer("bg", w: 300, h: 200, rect: doc.bounds, rgba: (200, 100, 50, 255))
        var top = layer("top", w: 300, h: 200, rect: IntRect(x: 0, y: 0, width: 150, height: 200), rgba: (128, 128, 128, 255))
        top.blendMode = .multiply
        doc.layers = [bg, top]
        let out = Compositor.compositeFull(doc)
        XCTAssertEqual(px(out, 300, 200, 10), [200, 100, 50, 255])
        let m = px(out, 300, 10, 10)
        XCTAssertEqual(m[0], 100, accuracy: 1)
        XCTAssertEqual(m[1], 50, accuracy: 1)
        XCTAssertEqual(m[2], 25, accuracy: 1)
    }

    func testClippingAndHiddenBase() {
        var doc = DocumentState(width: 300, height: 200)
        let base = layer("base", w: 300, h: 200, rect: IntRect(x: 0, y: 0, width: 100, height: 200), rgba: (255, 0, 0, 255))
        var clip = layer("clip", w: 300, h: 200, rect: doc.bounds, rgba: (0, 0, 255, 255))
        clip.clipping = true
        doc.layers = [base, clip]
        var out = Compositor.compositeFull(doc)
        XCTAssertEqual(px(out, 300, 50, 50), [0, 0, 255, 255])   // ベースの内側は青
        XCTAssertEqual(px(out, 300, 200, 50), [0, 0, 0, 0])      // 外側は透明
        doc.layers[0].visible = false
        out = Compositor.compositeFull(doc)
        XCTAssertEqual(px(out, 300, 50, 50), [0, 0, 0, 0])       // ベース非表示ならクリップも非表示
    }

    func testFolderPassThroughVsNormal() {
        var doc = DocumentState(width: 200, height: 200)
        let bg = layer("bg", w: 200, h: 200, rect: doc.bounds, rgba: (200, 200, 200, 255))
        var mul = layer("mul", w: 200, h: 200, rect: doc.bounds, rgba: (128, 128, 128, 255))
        mul.blendMode = .multiply
        var folder = LayerNode(name: "f", kind: .folder)
        folder.children = [mul]
        doc.layers = [bg, folder]
        // 通過: 乗算が背景に効く
        XCTAssertEqual(px(Compositor.compositeFull(doc), 200, 5, 5)[0], 100, accuracy: 1)
        // 通常（分離）: フォルダー内で透明に乗算 → そのまま灰色が乗る
        doc.layers[1].blendMode = .normal
        XCTAssertEqual(px(Compositor.compositeFull(doc), 200, 5, 5)[0], 128, accuracy: 1)
        // フォルダー不透明度 50%
        doc.layers[1].opacity = 0.5
        XCTAssertEqual(px(Compositor.compositeFull(doc), 200, 5, 5)[0], 164, accuracy: 1)
    }

    func testStrokeUndoRedo() {
        let ed = Editor(width: 300, height: 300)
        let lid = ed.doc.activeLayerID!
        XCTAssertTrue(ed.doc.node(lid)!.tiles.isEmpty)
        ed.beginStroke(StrokeInput(x: 20, y: 20, pressure: 1, time: 0), usePressure: false, zoom: 1)
        for i in 1...30 { ed.continueStroke(StrokeInput(x: 20 + Double(i) * 8, y: 20 + Double(i) * 8, pressure: 1, time: Double(i) / 120)) }
        ed.endStroke()
        let afterStroke = ed.doc.node(lid)!.tiles.pixel(100, 100)
        XCTAssertGreaterThan(afterStroke.3, 200)
        XCTAssertTrue(ed.canUndo)
        ed.undo()
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(100, 100).3, 0)
        ed.redo()
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(100, 100).3, afterStroke.3)
        // 2 回目のストロークで 1 回目のスナップショットが壊れていないこと（Copy-on-Write）
        ed.tool = .eraser
        ed.beginStroke(StrokeInput(x: 100, y: 100, pressure: 1, time: 0), usePressure: false, zoom: 1)
        ed.continueStroke(StrokeInput(x: 101, y: 101, pressure: 1, time: 0.01))
        ed.endStroke()
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(100, 100).3, 0)
        ed.undo()
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(100, 100).3, afterStroke.3)
    }

    func testStrokeRespectsSelectionAndLockAlpha() {
        let ed = Editor(width: 200, height: 200)
        let lid = ed.doc.activeLayerID!
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 200), transform: nil), op: .replace)
        ed.beginStroke(StrokeInput(x: 10, y: 50, pressure: 1, time: 0), usePressure: false, zoom: 1)
        ed.continueStroke(StrokeInput(x: 190, y: 50, pressure: 1, time: 0.1))
        ed.endStroke()
        XCTAssertGreaterThan(ed.doc.node(lid)!.tiles.pixel(50, 50).3, 200)
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(150, 50).3, 0)
    }

    func testLassoFillAndErase() {
        let ed = Editor(width: 200, height: 200)
        let lid = ed.doc.activeLayerID!
        ed.mainColor = SIMD3(1, 0, 0)
        let tri = CGMutablePath()
        tri.addLines(between: [CGPoint(x: 10, y: 10), CGPoint(x: 190, y: 10), CGPoint(x: 10, y: 190)])
        tri.closeSubpath()
        ed.lassoFill(path: tri)
        let t = ed.doc.node(lid)!.tiles
        XCTAssertEqual(t.pixel(30, 30).0, 255)
        XCTAssertEqual(t.pixel(30, 30).3, 255)
        XCTAssertEqual(t.pixel(170, 170).3, 0)   // 斜辺の外側
        // 選択範囲で制限された消去
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 50, height: 200), transform: nil), op: .replace)
        ed.lassoFill(path: CGPath(rect: CGRect(x: 0, y: 0, width: 200, height: 200), transform: nil), erase: true)
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(30, 30).3, 0)
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(80, 30).3, 255)
        ed.undo()
        XCTAssertEqual(ed.doc.node(lid)!.tiles.pixel(30, 30).3, 255)
    }

    func testFillReferenceModes() {
        let ed = Editor(width: 200, height: 200)
        // 線画レイヤー: 中央に縦線
        var lines = layer("line", w: 200, h: 200, rect: IntRect(x: 100, y: 0, width: 3, height: 200), rgba: (0, 0, 0, 255))
        lines.isReference = true
        var fillLayer = LayerNode(name: "fill")
        fillLayer.id = UUID()
        var doc = ed.doc
        doc.layers = [doc.layers[0], lines, fillLayer]
        doc.activeLayerID = fillLayer.id
        ed.load(doc, url: nil)
        ed.mainColor = SIMD3(1, 0, 0)
        ed.fillSettings.expand = 0
        ed.fillSettings.reference = .referenceLayers
        ed.fill(atX: 10, y: 10)
        let n = ed.doc.node(fillLayer.id)!
        XCTAssertEqual(n.tiles.pixel(50, 50).3, 255)
        XCTAssertEqual(n.tiles.pixel(150, 50).3, 0)   // 線の向こう側は塗られない
        // 編集レイヤーのみ参照だと全面
        ed.undo()
        ed.fillSettings.reference = .currentLayer
        ed.fill(atX: 10, y: 10)
        XCTAssertEqual(ed.doc.node(fillLayer.id)!.tiles.pixel(150, 50).3, 255)
    }

    func testGapClose() {
        let w = 120, h = 120
        // 隙間 2px のある四角形の枠
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        func set(_ x: Int, _ y: Int) { buf[(y * w + x) * 4 + 3] = 255 }
        for i in 20..<100 {
            set(i, 20); set(i, 99); set(20, i)
            if i < 58 || i > 60 { set(99, i) }
        }
        let mask = buf.withUnsafeBufferPointer {
            FloodFill.region(reference: $0.baseAddress!, width: w, height: h, seedX: 50, seedY: 50, tolerance: 0.1, gapClose: 3)
        }
        XCTAssertEqual(mask.value(50, 50), 255)
        XCTAssertEqual(mask.value(5, 5), 0, "隙間から外に漏れていない")
        let leak = buf.withUnsafeBufferPointer {
            FloodFill.region(reference: $0.baseAddress!, width: w, height: h, seedX: 50, seedY: 50, tolerance: 0.1, gapClose: 0)
        }
        XCTAssertEqual(leak.value(5, 5), 255, "隙間閉じなしでは漏れる")
    }

    func testTransformMoveAndScale() {
        let ed = Editor(width: 300, height: 300)
        var doc = ed.doc
        let l = layer("sq", w: 300, h: 300, rect: IntRect(x: 10, y: 10, width: 20, height: 20), rgba: (0, 255, 0, 255))
        doc.layers = [l]
        doc.activeLayerID = l.id
        ed.load(doc, url: nil)
        XCTAssertTrue(ed.beginTransform())
        var p = TransformParams()
        p.tx = 100
        p.ty = 50
        p.sx = 2
        p.sy = 2
        ed.updateTransform(p)
        ed.commitTransform()
        let t = ed.doc.node(l.id)!.tiles
        XCTAssertEqual(t.pixel(15, 15).3, 0)               // 元の位置は空
        XCTAssertEqual(t.pixel(120, 70).3, 255)            // 中心 (20,20)+(100,50)
        XCTAssertEqual(t.pixel(120 - 18, 70 - 18).3, 255)  // 2 倍で ±20
        XCTAssertEqual(t.pixel(120 - 22, 70).3, 0)
        ed.undo()
        XCTAssertEqual(ed.doc.node(l.id)!.tiles.pixel(15, 15).3, 255)
    }

    func testTransformSelectionOnlyLiftsSelected() {
        let ed = Editor(width: 200, height: 200)
        var doc = ed.doc
        let l = layer("sq", w: 200, h: 200, rect: IntRect(x: 0, y: 0, width: 100, height: 100), rgba: (0, 0, 255, 255))
        doc.layers = [l]
        doc.activeLayerID = l.id
        ed.load(doc, url: nil)
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 50, height: 100), transform: nil), op: .replace)
        ed.beginTransform()
        var p = TransformParams()
        p.tx = 120
        ed.updateTransform(p)
        ed.commitTransform()
        let t = ed.doc.node(l.id)!.tiles
        XCTAssertEqual(t.pixel(25, 50).3, 0)      // 持ち上げた部分は空
        XCTAssertEqual(t.pixel(75, 50).3, 255)    // 選択外は残る
        XCTAssertEqual(t.pixel(145, 50).3, 255)   // 移動先
        XCTAssertEqual(ed.doc.selection?.value(145, 50), 255)  // 選択範囲も移動
    }

    func testSelectionOps() {
        let w = 100, h = 100
        let a = SelectionMask.fromPath(CGPath(rect: CGRect(x: 0, y: 0, width: 60, height: 100), transform: nil), width: w, height: h)
        let b = SelectionMask.fromPath(CGPath(rect: CGRect(x: 40, y: 0, width: 60, height: 100), transform: nil), width: w, height: h)
        XCTAssertEqual(SelectionMask.combine(a, b, op: .add)!.bounds, IntRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(SelectionMask.combine(a, b, op: .subtract)!.bounds, IntRect(x: 0, y: 0, width: 40, height: 100))
        XCTAssertEqual(SelectionMask.combine(a, b, op: .intersect)!.bounds, IntRect(x: 40, y: 0, width: 20, height: 100))
        XCTAssertEqual(a.inverted()!.bounds, IntRect(x: 60, y: 0, width: 40, height: 100))
        XCTAssertFalse(a.outline.isEmpty)
    }

    func testLayerTreeOps() {
        let ed = Editor(width: 100, height: 100)
        let l1 = ed.doc.activeLayerID!
        ed.addFolder()
        let folder = ed.doc.activeLayerID!
        ed.setActiveLayer(l1)
        ed.moveActiveLayer(up: true)   // 展開中のフォルダーに入る
        XCTAssertEqual(ed.doc.indexPath(of: l1)!.count, 2)
        ed.moveActiveLayer(up: true)   // フォルダーから出る
        XCTAssertEqual(ed.doc.indexPath(of: l1)!.count, 1)
        ed.moveLayer(l1, relativeTo: folder, intoFolder: true)
        XCTAssertEqual(ed.doc.node(folder)!.children.first?.id, l1)
        // フォルダーを自分の子孫へは移動できない
        ed.moveLayer(folder, relativeTo: l1, intoFolder: false)
        XCTAssertEqual(ed.doc.indexPath(of: folder)!.count, 1)
        ed.undo(); ed.undo(); ed.undo()
        XCTAssertEqual(ed.doc.indexPath(of: l1)!.count, 1)
    }

    func testMergeDownKeepsBlend() {
        let ed = Editor(width: 100, height: 100)
        var doc = ed.doc
        let lower = layer("lower", w: 100, h: 100, rect: doc.bounds, rgba: (200, 200, 200, 255))
        var upper = layer("upper", w: 100, h: 100, rect: doc.bounds, rgba: (128, 128, 128, 255))
        upper.blendMode = .multiply
        doc.layers = [lower, upper]
        doc.activeLayerID = upper.id
        ed.load(doc, url: nil)
        let before = Compositor.compositeFull(ed.doc)
        ed.mergeDown()
        XCTAssertEqual(ed.doc.layers.count, 1)
        let after = Compositor.compositeFull(ed.doc)
        XCTAssertEqual(px(before, 100, 5, 5), px(after, 100, 5, 5))
    }

    func testPressureRampHasNoJump() {
        // 強い筆圧でいきなり描き始めても、隣接ダブの半径の変化が小さいこと
        var b = BrushSettings(name: "t")
        b.size = 40
        b.spacing = 0.05
        let e = StrokeEngine(brush: b, usePressure: true, zoom: 1)
        var radii: [Float] = []
        var alphas: [Float] = []
        e.emit = { radii.append($0.radius); alphas.append($0.alpha) }
        e.begin(StrokeInput(x: 0, y: 0, pressure: 1, time: 0))
        for i in 1...100 {
            e.add(StrokeInput(x: Double(i) * 4, y: 0, pressure: i > 90 ? 0 : 1, time: Double(i) / 200))
        }
        e.end()
        XCTAssertGreaterThan(radii.count, 10)
        XCTAssertLessThan(radii.first!, 3)
        for i in 1..<radii.count {
            // 相対変化が大きくないこと（ダブ間隔 = 半径の 10% 程度なので変化量もそれに比例）
            XCTAssertLessThan(abs(radii[i] - radii[i - 1]), max(1.5, radii[i - 1] * 0.2), "dab \(i)")
        }
        XCTAssertGreaterThan(radii.max()!, 18)
    }

    /// サイズ・角度のランダムがあっても、同じ入力なら同じ画素になること
    func testRandomizedStrokeIsDeterministic() {
        func draw(startY: Double) -> [UInt8] {
            let ed = Editor(width: 200, height: 100)
            var b = ed.currentBrush
            b.size = 20
            b.sizeJitter = 0.8
            b.angleJitter = 1
            b.tipID = "chalk"
            ed.currentBrush = b
            for i in 0...40 {
                let s = StrokeInput(x: 10 + Double(i) * 4, y: startY, pressure: 1, time: Double(i) / 100)
                if i == 0 { ed.beginStroke(s, usePressure: false, zoom: 1) } else { ed.continueStroke(s) }
            }
            ed.endStroke()
            return Compositor.compositeFull(ed.doc)
        }
        XCTAssertEqual(draw(startY: 50), draw(startY: 50))
        XCTAssertNotEqual(draw(startY: 50), draw(startY: 50.5))
    }

    /// 円の先端のサイズのランダムは、ダブの大きさを変えずに輪郭だけを荒らすこと。同じ入力なら同じ画素で、線は途切れない
    func testRoundSizeJitterRoughensEdgeOnly() {
        func draw(size: Float, jitter: Float, fineness: Float = 0.5) -> [UInt8] {
            let ed = Editor(width: 200, height: 100)
            var b = BrushSettings.defaultPresets[0]
            b.size = size
            b.sizeJitter = jitter
            b.sizeJitterFineness = fineness
            ed.currentBrush = b
            for i in 0...40 {
                let s = StrokeInput(x: 20 + Double(i) * 4, y: 50, pressure: 1, time: Double(i) / 100)
                if i == 0 { ed.beginStroke(s, usePressure: false, zoom: 1) } else { ed.continueStroke(s) }
            }
            ed.endStroke()
            return Compositor.compositeFull(ed.doc)
        }
        XCTAssertEqual(draw(size: 20, jitter: 0.6), draw(size: 20, jitter: 0.6))
        XCTAssertNotEqual(draw(size: 20, jitter: 0.6), draw(size: 20, jitter: 0))
        XCTAssertNotEqual(draw(size: 20, jitter: 0.6), draw(size: 20, jitter: 0.6, fineness: 0.1))
        XCTAssertEqual(draw(size: 20, jitter: 0), draw(size: 20, jitter: 0, fineness: 0.1))
        // 太さは保たれる（細い線が縮んで、だまになったり途切れたりしない）。紙が不透明なので、アルファではなく暗さで測る
        for size in [3, 5, 7, 20] as [Float] {
            let plain = draw(size: size, jitter: 0), rough = draw(size: size, jitter: 0.6)
            func columns(_ p: [UInt8]) -> [Double] {
                (25..<175).map { x in (0..<100).reduce(0.0) { $0 + Double(255 - Int(p[($1 * 200 + x) * 4])) } }
            }
            let a = columns(plain), b = columns(rough)
            XCTAssertGreaterThan(a.min()!, 0)
            XCTAssertEqual(b.reduce(0, +) / a.reduce(0, +), 1, accuracy: 0.15, "size \(size)")
            for (i, (p, r)) in zip(a, b).enumerated() { XCTAssertGreaterThan(r, p * 0.6, "size \(size) x \(i + 25)") }
        }

        var b = BrushSettings.defaultPresets[0]
        b.size = 20
        b.sizeJitter = 1
        let e = StrokeEngine(brush: b, usePressure: false)
        var radii: Set<Float> = []
        e.emit = { radii.insert($0.radius) }
        e.begin(StrokeInput(x: 0, y: 0, pressure: 1, time: 0))
        for i in 1...20 { e.add(StrokeInput(x: Double(i) * 5, y: 0, pressure: 1, time: Double(i) / 100)) }
        e.end()
        XCTAssertEqual(radii, [10])
    }

    /// 画像の先端を縮めて細い線を描いても、薄くならないこと。不透明度の上限は超えないこと
    func testImageTipStaysDenseWhenSmall() {
        func core(tip: String, size: Float, opacity: Float) -> Double {
            let ed = Editor(width: 200, height: 60)
            var b = BrushSettings.defaultPresets[0]
            b.tipID = tip
            b.size = size
            b.opacity = opacity
            ed.currentBrush = b
            ed.mainColor = SIMD3(0, 0, 0)
            for i in 0...32 {
                let s = StrokeInput(x: 20 + Double(i) * 5, y: 30, pressure: 1, time: Double(i) / 120)
                if i == 0 { ed.beginStroke(s, usePressure: false, zoom: 1) } else { ed.continueStroke(s) }
            }
            ed.endStroke()
            let p = Compositor.compositeFull(ed.doc)
            var sum = 0.0
            for y in 29...30 { for x in 50..<150 { sum += Double(255 - Int(p[(y * 200 + x) * 4])) / 255 } }
            return sum / 200
        }
        for tip in ["pencil", "chalk", "bristle", "flat"] {
            for size in [5, 12, 30] as [Float] {
                XCTAssertGreaterThan(core(tip: tip, size: size, opacity: 1), 0.8, "\(tip) \(size)")
                XCTAssertLessThan(core(tip: tip, size: size, opacity: 0.5), 0.51, "\(tip) \(size)")
            }
        }
    }

    /// 線の補正の見本に、手ブレ補正・筆圧のならし・抜きの違いが出ること。同じ設定なら同じ絵になること
    func testHandlingPreviewShowsCorrection() {
        func draw(_ change: (inout BrushSettings) -> Void) -> Data? {
            var b = BrushSettings.defaultPresets[0]
            change(&b)
            return BrushPreview.handling(b, tips: BrushTip.builtins(), width: 464, height: 240, color: SIMD3(0, 0, 0)).flatMap(ImageUtil.pngData)
        }
        let base = draw { _ in }
        XCTAssertNotNil(base)
        XCTAssertEqual(base, draw { _ in })
        XCTAssertNotEqual(base, draw { $0.smoothing = 0.8 })
        XCTAssertNotEqual(base, draw { $0.pressureSmoothing = 1 })
        XCTAssertNotEqual(base, draw { $0.liftTaper = 0 })
    }

    /// 見本は別のスレッドで同時に描いても、いつも同じ絵になること（画面では裏で描く）
    func testPreviewRendersOffMainThread() async {
        let tips = BrushTip.builtins()
        let brushes = [BrushSettings.defaultPresets[0], BrushSettings.defaultPresets[4]]
        @Sendable func draw(_ b: BrushSettings) -> Data? {
            BrushPreview.stroke(b, eraser: false, tips: tips, width: 232, height: 84, color: SIMD3(0, 0, 0)).flatMap { ImageUtil.pngData($0.image) }
        }
        let expected = brushes.map(draw)
        XCTAssertFalse(expected.contains(nil))
        await withTaskGroup(of: (Int, Data?).self) { group in
            for i in 0..<8 { group.addTask { (i % 2, draw(brushes[i % 2])) } }
            for await (i, data) in group { XCTAssertEqual(data, expected[i]) }
        }
    }

    /// 並べ替え後に dirty 範囲だけ再合成した結果が、全体を合成し直した結果と一致すること
    func testReorderDirtyRectIsSufficient() {
        let w = 400, h = 300
        let ed = Editor(width: w, height: h)
        var doc = ed.doc
        let a = layer("a", w: w, h: h, rect: IntRect(x: 20, y: 20, width: 100, height: 100), rgba: (255, 0, 0, 255))
        var b = layer("b", w: w, h: h, rect: IntRect(x: 60, y: 60, width: 200, height: 100), rgba: (0, 0, 255, 255))
        b.blendMode = .multiply
        var c = layer("c", w: w, h: h, rect: IntRect(x: 0, y: 0, width: 400, height: 300), rgba: (0, 128, 0, 128))
        c.clipping = true
        var folder = LayerNode(name: "f", kind: .folder)
        folder.children = [layer("d", w: w, h: h, rect: IntRect(x: 250, y: 150, width: 100, height: 100), rgba: (10, 200, 10, 255))]
        doc.layers = [doc.layers[0], a, b, c, folder]
        doc.activeLayerID = b.id
        ed.load(doc, url: nil)
        var buf = Compositor.compositeFull(ed.doc)
        _ = ed.takeDirtyRect()
        func check(_ what: String) {
            let r = ed.takeDirtyRect()
            buf.withUnsafeMutableBufferPointer { p in
                Compositor.composite(ed.doc, rect: r, into: p.baseAddress!, bufferWidth: w)
            }
            XCTAssertEqual(buf, Compositor.compositeFull(ed.doc), what)
        }
        ed.moveActiveLayer(up: false); check("b を下へ")
        ed.moveActiveLayer(up: true); check("b を上へ")
        ed.moveLayer(a.id, relativeTo: folder.id, intoFolder: true); check("a をフォルダーへ")
        ed.moveLayer(folder.id, relativeTo: ed.doc.layers[0].id, intoFolder: false); check("フォルダーを下へ")
        ed.undo(); check("undo")
    }

    func testDropPlacement() {
        let ed = Editor(width: 64, height: 64)
        let l1 = ed.doc.activeLayerID!
        ed.addLayer(); let l2 = ed.doc.activeLayerID!
        ed.addLayer(); let l3 = ed.doc.activeLayerID!
        ed.addFolder(); let f = ed.doc.activeLayerID!
        // 下から: 用紙, l1, l2, l3, f
        func order() -> [UUID] { ed.doc.layers.map(\.id) }
        ed.moveLayer(l3, relativeTo: l1, placement: .below)
        XCTAssertEqual(Array(order().dropFirst()), [l3, l1, l2, f])
        ed.moveLayer(l3, relativeTo: l2, placement: .above)
        XCTAssertEqual(Array(order().dropFirst()), [l1, l2, l3, f])
        ed.moveLayer(l1, relativeTo: f, placement: .into)
        XCTAssertEqual(ed.doc.node(f)!.children.map(\.id), [l1])
        // 位置が変わらない移動は履歴に積まない
        let before = ed.undoLabel
        ed.moveLayer(l3, relativeTo: l2, placement: .above)
        XCTAssertEqual(ed.undoLabel, before)
        // フォルダーでないレイヤーの中には入れない
        ed.moveLayer(l2, relativeTo: l3, placement: .into)
        XCTAssertEqual(Array(order().dropFirst()), [l2, l3, f])
    }

    func testMultipleLayerSelection() {
        let ed = Editor(width: 64, height: 64)
        let paper = ed.doc.layers[0].id
        let l1 = ed.doc.activeLayerID!
        ed.addLayer(); let l2 = ed.doc.activeLayerID!
        ed.addLayer(); let l3 = ed.doc.activeLayerID!
        ed.addLayer(); let l4 = ed.doc.activeLayerID!
        func order() -> [UUID] { ed.doc.layers.map(\.id) }
        // l4 を編集中に l1, l3 を追加で選択 → 下から順に並ぶ
        ed.toggleLayerSelection(l1)
        ed.toggleLayerSelection(l3)
        XCTAssertEqual(ed.targetLayerIDs, [l1, l3, l4])
        // まとめて用紙の下へ（並び順は保つ）
        ed.moveSelectedLayers(relativeTo: paper, placement: .below)
        XCTAssertEqual(order(), [l1, l3, l4, paper, l2])
        ed.undo()
        XCTAssertEqual(order(), [paper, l1, l2, l3, l4])
        // フォルダーにまとめる: 一番上（l4）の位置に作られる
        ed.groupSelectedLayers()
        XCTAssertEqual(order().prefix(2), [paper, l2])
        XCTAssertEqual(ed.doc.layers[2].children.map(\.id), [l1, l3, l4])
        ed.undo()
        // 範囲選択と削除
        ed.setActiveLayer(l2)
        XCTAssertTrue(ed.selectedLayerIDs.isEmpty)
        ed.selectLayerRange(to: l4)
        XCTAssertEqual(ed.targetLayerIDs, [l2, l3, l4])
        ed.deleteSelectedLayers()
        XCTAssertEqual(order(), [paper, l1])
        XCTAssertEqual(ed.doc.activeLayerID, l1)
        XCTAssertTrue(ed.selectedLayerIDs.isEmpty)
    }

    /// 2 枚のレイヤー（a: 左上の赤、b: 右下の青）を両方選んだ編集
    func twoSelectedLayers(w: Int = 200, h: Int = 200) -> (Editor, UUID, UUID) {
        let ed = Editor(width: w, height: h)
        var doc = ed.doc
        let a = layer("a", w: w, h: h, rect: IntRect(x: 10, y: 10, width: 20, height: 20), rgba: (255, 0, 0, 255))
        let b = layer("b", w: w, h: h, rect: IntRect(x: 60, y: 60, width: 20, height: 20), rgba: (0, 0, 255, 255))
        doc.layers = [a, b]
        doc.activeLayerID = b.id
        ed.load(doc, url: nil)
        ed.toggleLayerSelection(a.id)
        return (ed, a.id, b.id)
    }

    /// 複数のレイヤーを選んで移動すると全部が同じだけ動き、取り消しは 1 回で全部戻る
    func testMultiLayerMoveAndUndoOnce() throws {
        let (ed, a, b) = twoSelectedLayers()
        XCTAssertTrue(ed.beginTransform())
        let f = try XCTUnwrap(ed.floating)
        XCTAssertEqual(Set(f.layerIDs), [a, b])
        XCTAssertEqual(f.layerID, b, "代表は編集レイヤー")
        XCTAssertEqual(f.sourceRect, IntRect(x: 10, y: 10, width: 70, height: 70), "枠は全部をまとめた範囲")
        var p = TransformParams(); p.tx = 100
        ed.updateTransform(p)
        // 確定前のプレビューでも両方動いて見える
        let shown = Compositor.compositeFull(ed.doc, options: ed.compositeOptions())
        XCTAssertEqual(px(shown, 200, 120, 20)[0], 255)
        XCTAssertEqual(px(shown, 200, 170, 70)[2], 255)
        XCTAssertEqual(px(shown, 200, 20, 20)[3], 0)
        ed.commitTransform()
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).3, 0)
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(120, 20).0, 255)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(70, 70).3, 0)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(170, 70).2, 255)
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(170, 70).3, 0, "レイヤーの中身は混ざらない")
        XCTAssertEqual(ed.undoLabel, L("変形"))
        ed.undo()
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).0, 255)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(70, 70).2, 255)
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(120, 20).3, 0)
        XCTAssertFalse(ed.canUndo, "1 回で全部戻る")
    }

    /// 拡大は全部をまとめた枠の中心を基準にする（左右反転なら並びも入れ替わる）
    func testMultiLayerFlipUsesSharedFrame() {
        let (ed, a, b) = twoSelectedLayers()
        XCTAssertTrue(ed.beginTransform())
        var p = TransformParams(); p.sx = -1
        ed.updateTransform(p)
        ed.commitTransform()
        // 枠は x: 10..<80。a(10..<30) は 60..<80 へ、b(60..<80) は 10..<30 へ
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(70, 20).0, 255)
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).3, 0)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(20, 70).2, 255)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(70, 70).3, 0)
    }

    /// 選択範囲があれば、どのレイヤーもその中だけを持ち上げる（単一レイヤーと同じ）
    func testMultiLayerMoveRespectsSelection() {
        let (ed, a, b) = twoSelectedLayers()
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 20, height: 200), transform: nil), op: .replace)
        XCTAssertTrue(ed.beginTransform())
        XCTAssertEqual(ed.floating?.layerIDs, [a], "選択範囲の中が空のレイヤーは持ち上げない")
        var p = TransformParams(); p.ty = 100
        ed.updateTransform(p)
        ed.commitTransform()
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(15, 115).0, 255)
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(25, 15).0, 255, "選択外は残る")
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(70, 70).2, 255)
        XCTAssertEqual(ed.doc.selection?.value(10, 150), 255, "選択範囲も一緒に動く")
    }

    /// ロック・非表示のレイヤーは動かさない。フォルダーを選べば中のレイヤーが動く
    func testMultiLayerTargetsSkipLockedAndExpandFolders() {
        let (ed, a, b) = twoSelectedLayers()
        ed.setLayerProperty(a, label: "lock") { $0.locked = true }
        XCTAssertEqual(ed.editableTargetLayerIDs(), [b])
        ed.setLayerProperty(a, label: "unlock") { $0.locked = false }
        ed.setLayerProperty(b, label: "hide") { $0.visible = false }
        XCTAssertEqual(ed.editableTargetLayerIDs(), [a])
        ed.setLayerProperty(b, label: "show") { $0.visible = true }
        ed.groupSelectedLayers()
        let folder = ed.doc.layers[0].id
        ed.setActiveLayer(folder)
        XCTAssertEqual(ed.editableTargetLayerIDs(), [a, b])
        XCTAssertEqual(ed.editableTargetLayerIDs(expandFolders: false), [])
        XCTAssertTrue(ed.beginTransform())
        XCTAssertEqual(ed.floating?.layerIDs, [a, b])
    }

    /// 色調補正は選んだレイヤーすべてにかかり、取り消しは 1 回
    func testMultiLayerAdjustment() {
        let (ed, a, b) = twoSelectedLayers()
        XCTAssertTrue(ed.previewAdjustment(ColorAdjustment(hue: 180)))
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).0, 255, "プレビュー中は中身を変えない")
        let shown = Compositor.compositeFull(ed.doc, options: ed.compositeOptions())
        XCTAssertEqual(px(shown, 200, 20, 20)[1], 255, "赤 → シアン")
        XCTAssertEqual(px(shown, 200, 70, 70)[0], 255, "青 → 黄")
        ed.commitAdjustment()
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).0, 0)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(70, 70).0, 255)
        ed.undo()
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).0, 255)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(70, 70).2, 255)
        XCTAssertFalse(ed.canUndo)
    }

    /// 不透明度・ロック・表示・消去・複製を選んだレイヤーすべてに
    func testMultiLayerPropertiesVisibilityClearDuplicate() {
        let (ed, a, b) = twoSelectedLayers()
        // スライダーのドラッグは 1 つの操作にまとまる
        ed.setTargetLayersProperty(label: L("不透明度"), coalesce: true) { $0.opacity = 0.8 }
        ed.setTargetLayersProperty(label: L("不透明度"), coalesce: true) { $0.opacity = 0.5 }
        XCTAssertEqual(ed.doc.node(a)!.opacity, 0.5)
        XCTAssertEqual(ed.doc.node(b)!.opacity, 0.5)
        ed.undo()
        XCTAssertEqual(ed.doc.node(a)!.opacity, 1)
        XCTAssertEqual(ed.doc.node(b)!.opacity, 1)
        XCTAssertFalse(ed.canUndo)
        // 選択中の行の目を押すと全部が同じ状態になる
        ed.toggleVisibility(a)
        XCTAssertFalse(ed.doc.node(a)!.visible)
        XCTAssertFalse(ed.doc.node(b)!.visible)
        ed.undo()
        XCTAssertTrue(ed.doc.node(a)!.visible && ed.doc.node(b)!.visible)
        // 選んでいない行の目はその行だけ
        ed.addLayer()
        let c = ed.doc.activeLayerID!
        ed.setActiveLayer(b)
        ed.toggleLayerSelection(a)
        ed.toggleVisibility(c)
        XCTAssertFalse(ed.doc.node(c)!.visible)
        XCTAssertTrue(ed.doc.node(a)!.visible && ed.doc.node(b)!.visible)
        // 消去は両方から
        ed.clearSelectionContent()
        XCTAssertTrue(ed.doc.node(a)!.tiles.keys.isEmpty)
        XCTAssertTrue(ed.doc.node(b)!.tiles.keys.isEmpty)
        ed.undo()
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).0, 255)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(70, 70).2, 255)
        // 複製: それぞれのすぐ上に作り、複製したものを選ぶ
        ed.duplicateSelectedLayers()
        XCTAssertEqual(ed.doc.layers.count, 5)
        XCTAssertEqual(ed.doc.layers[0].id, a)
        XCTAssertEqual(ed.doc.layers[2].id, b)
        XCTAssertEqual(ed.doc.activeLayerID, ed.doc.layers[3].id)
        XCTAssertEqual(ed.selectedLayerIDs, [ed.doc.layers[1].id])
        ed.undo()
        XCTAssertEqual(ed.doc.layers.map(\.id), [a, b, c])
    }

    /// 移動の途中で選ぶレイヤーを変えたら、それまでの分を確定する
    func testChangingLayerSelectionCommitsFloating() {
        let (ed, a, b) = twoSelectedLayers()
        ed.toggleLayerSelection(a)
        XCTAssertTrue(ed.beginTransform())
        XCTAssertEqual(ed.floating?.layerIDs, [b])
        var p = TransformParams(); p.tx = 50
        ed.updateTransform(p)
        ed.toggleLayerSelection(a)
        XCTAssertNil(ed.floating)
        XCTAssertEqual(ed.doc.node(b)!.tiles.pixel(120, 70).2, 255)
        XCTAssertEqual(ed.doc.node(a)!.tiles.pixel(20, 20).0, 255)
    }

    /// 選択範囲の移動を繰り返しても、移動先にあった画素を巻き込まない
    func testRepeatedMoveKeepsFloating() {
        let w = 300, h = 100
        let ed = Editor(width: w, height: h)
        var doc = ed.doc
        var l = layer("l", w: w, h: h, rect: IntRect(x: 0, y: 0, width: 50, height: 50), rgba: (255, 0, 0, 255))
        let blue = layer("b", w: w, h: h, rect: IntRect(x: 100, y: 0, width: 50, height: 50), rgba: (0, 0, 255, 255))
        for key in blue.tiles.keys {
            // 同じレイヤーに青い四角も置く
            let t = l.tiles.mutableTile(key, gen: 0)
            let src = blue.tiles[key]!
            src.withRGBA { sp in
                for i in 0..<(kTilePixelCount * 4) where sp[i] != 0 { t.pixels[i] = sp[i] }
            }
        }
        doc.layers = [l]
        doc.activeLayerID = l.id
        ed.load(doc, url: nil)
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 50, height: 50), transform: nil), op: .replace)

        // 1 回目の移動: 青の上へ
        XCTAssertTrue(ed.beginTransform())
        ed.recordTransformStep()
        var p = TransformParams(); p.tx = 100
        ed.updateTransform(p)
        // 2 回目の移動: さらに右へ（確定していないので青は持ち上がらない）
        XCTAssertTrue(ed.beginTransform())
        ed.recordTransformStep()
        p.tx = 200
        ed.updateTransform(p)
        XCTAssertEqual(ed.doc.node(l.id)!.tiles.pixel(25, 25).3, 255, "確定前はレイヤーは変更されない")

        // Undo はフローティング内で 1 回分戻る
        ed.undo()
        XCTAssertNotNil(ed.floating)
        XCTAssertEqual(ed.floating!.params.tx, 100)
        p.tx = 200
        ed.updateTransform(p)

        ed.deselect()  // 選択解除で確定
        XCTAssertNil(ed.floating)
        let t = ed.doc.node(l.id)!.tiles
        XCTAssertEqual(t.pixel(25, 25).3, 0)
        XCTAssertEqual(t.pixel(125, 25).2, 255, "青は元の位置に残る")
        XCTAssertEqual(t.pixel(225, 25).0, 255, "赤は移動先に")
        XCTAssertEqual(t.pixel(225, 25).2, 0, "青を巻き込んでいない")
    }

    func testDrawingCommitsFloatingAndDeleteClearsIt() {
        let w = 200, h = 100
        let ed = Editor(width: w, height: h)
        var doc = ed.doc
        let l = layer("l", w: w, h: h, rect: IntRect(x: 0, y: 0, width: 50, height: 50), rgba: (255, 0, 0, 255))
        doc.layers = [l]
        doc.activeLayerID = l.id
        ed.load(doc, url: nil)
        ed.select(path: CGPath(rect: CGRect(x: 0, y: 0, width: 50, height: 50), transform: nil), op: .replace)
        ed.beginTransform()
        var p = TransformParams(); p.tx = 100
        ed.updateTransform(p)
        ed.clearSelectionContent()  // Delete: 持ち上げた画素を消す
        XCTAssertNil(ed.floating)
        XCTAssertEqual(ed.doc.node(l.id)!.tiles.pixel(25, 25).3, 0)
        XCTAssertEqual(ed.doc.node(l.id)!.tiles.pixel(125, 25).3, 0)
        ed.undo()
        XCTAssertEqual(ed.doc.node(l.id)!.tiles.pixel(25, 25).3, 255)

        ed.beginTransform()
        ed.updateTransform(p)
        ed.beginStroke(StrokeInput(x: 10, y: 90, pressure: 1, time: 0), usePressure: false, zoom: 1)
        ed.endStroke()
        XCTAssertNil(ed.floating, "描き始めると確定される")
        XCTAssertEqual(ed.doc.node(l.id)!.tiles.pixel(125, 25).3, 255)
    }

    /// 新しい項目が無い古い保存データも読める
    func testBrushSettingsDecodesOldData() throws {
        let json = #"[{"name":"古いペン","size":12,"hardness":0.5}]"#
        let b = try JSONDecoder().decode([BrushSettings].self, from: Data(json.utf8))
        XCTAssertEqual(b[0].name, "古いペン")
        XCTAssertEqual(b[0].size, 12)
        XCTAssertEqual(b[0].sizeJitter, 0)
        XCTAssertEqual(b[0].sizeJitterFineness, 0.5)
        XCTAssertEqual(b[0].spacing, BrushSettings(name: "").spacing)
        // 往復
        let again = try JSONDecoder().decode([BrushSettings].self, from: JSONEncoder().encode(b))
        XCTAssertEqual(again, b)
        var edited = b[0]
        edited.sizeJitterFineness = 0.8
        XCTAssertNotEqual(edited, b[0])
        XCTAssertEqual(try JSONDecoder().decode(BrushSettings.self, from: JSONEncoder().encode(edited)), edited)
    }
}
