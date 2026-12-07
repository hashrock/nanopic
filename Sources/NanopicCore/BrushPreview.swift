import CoreGraphics
import Foundation

/// ブラシの設定の見本（ブラシの詳細に出す）。本物のブラシの処理で、筆圧を上げて下げる S 字のストロークを描く
public enum BrushPreview {
    /// 筆圧（0...1）に対する太さ・不透明度の割合（StrokeEngine と同じ計算。ならし・抜きは入れない）
    public static func pressureResponse(_ b: BrushSettings, pressure p: Double) -> (size: Double, opacity: Double) {
        let c = pow(min(max(p, 0), 1), Double(max(b.pressureGamma, 0.05)))
        let size = b.sizePressure ? Double(b.minSizeRatio) + (1 - Double(b.minSizeRatio)) * c : 1
        var op = b.opacityPressure ? Double(b.minOpacityRatio) + (1 - Double(b.minOpacityRatio)) * c : 1
        if b.sizePressure && b.minSizeRatio < 0.01 { op *= min(1, c * 8) }
        return (size, op * Double(b.opacity))
    }

    /// 見本のストロークの筆圧（入りと抜きで弱く、真ん中で強い）
    static func pressure(at u: Double) -> Double {
        max(0.02, pow(sin(.pi * min(max(u, 0), 1)), 0.6))
    }

    /// S 字のストロークを描いた画像。大きすぎるブラシは縮めて描き、その倍率も返す。
    /// 色混ぜ・ぼかし・ゆがみ・消しゴムは下の絵がないと分からないので、2 色の帯を敷いてから描く
    public static func stroke(_ brush: BrushSettings, eraser: Bool, source: Editor, width: Int, height: Int,
                              color: SIMD3<Float>) -> (image: CGImage, scale: Double)? {
        let ed = Editor(width: width, height: height)
        ed.adoptToolState(from: source)
        ed.tool = eraser ? .eraser : .brush
        var b = brush
        let maxSize = Float(height) * 0.55
        let scale = b.size > maxSize ? Double(maxSize / b.size) : 1
        if scale < 1 { b.size = maxSize }
        ed.currentBrush = b
        ed.mainColor = color
        guard let layer = ed.doc.activeLayer?.id else { return nil }
        if eraser || b.mixEnabled || b.blurAmount > 0 || b.hasWarp {
            let half = width / 2
            ed.paintMasks([
                Editor.MaskPaint(bounds: IntRect(x: 0, y: 0, width: half, height: height), color: SIMD3(0.55, 0.74, 0.95)) { _, _ in 255 },
                Editor.MaskPaint(bounds: IntRect(x: half, y: 0, width: width - half, height: height), color: SIMD3(0.98, 0.76, 0.55)) { _, _ in 255 },
            ], layerID: layer, label: "")
        }
        // S 字の道筋を 2px ごとに、一定の速さで（同じ設定なら必ず同じ絵）
        let x0 = Double(width) * 0.08, x1 = Double(width) * 0.92
        let amp = Double(height) * 0.22, mid = Double(height) / 2
        let n = max(2, Int((x1 - x0) / 2))
        var samples: [StrokeInput] = []
        var t = 0.0
        var last: (Double, Double)?
        for i in 0...n {
            let u = Double(i) / Double(n)
            let x = x0 + (x1 - x0) * u
            let y = mid - amp * sin(2 * .pi * u)
            if let l = last { t += hypot(x - l.0, y - l.1) / 800 }
            last = (x, y)
            samples.append(StrokeInput(x: x, y: y, pressure: pressure(at: u), time: t))
        }
        guard ed.beginStroke(samples[0], usePressure: true, zoom: 1) else { return nil }
        for s in samples.dropFirst() { ed.continueStroke(s) }
        ed.endStroke()
        return ed.flattenedImage().map { ($0, scale) }
    }
}
