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

    /// 手ブレ補正・筆圧のならし・抜き・サイズ変化の滑らかさの効きを見せる絵。
    /// 手が揺れて筆圧も急に変わる同じ動きを、上は補正なし、下は今の設定で描く
    public static func handling(_ brush: BrushSettings, source: Editor, width: Int, height: Int, color: SIMD3<Float>) -> CGImage? {
        let ed = Editor(width: width, height: height)
        ed.adoptToolState(from: source)
        ed.tool = .brush
        ed.mainColor = color
        // 線の形だけを見せるので、消しゴムや色混ぜなどでも普通のブラシとして描く。太さは差が分かる範囲に収める
        var b = brush
        b.kind = .brush
        b.mixEnabled = false
        b.blurAmount = 0
        b.warpPush = 0; b.warpRadial = 0; b.warpTwist = 0
        b.size = min(max(b.size, Float(height) * 0.09), Float(height) * 0.15)
        var raw = b
        raw.smoothing = 0
        raw.pressureSmoothing = 0
        raw.liftTaper = 0
        raw.pressureSlope = 2
        for (i, setting) in [raw, b].enumerated() {
            ed.currentBrush = setting
            let samples = shakySamples(width: Double(width), centerY: Double(height) * (i == 0 ? 0.3 : 0.79), amplitude: Double(height) * 0.07)
            // 画面には半分の大きさで出すので、手ブレ補正の速さの基準（画面上の速さ）もそれに合わせる
            guard ed.beginStroke(samples[0], usePressure: true, zoom: 0.5) else { return nil }
            for s in samples.dropFirst() { ed.continueStroke(s) }
            ed.endStroke()
        }
        return ed.flattenedImage()
    }

    /// 揺れる手の動き（毎回同じ）。いきなり強く入り、途中で急に弱く・強くなり、強いまま離す。
    /// 筆圧のならしや抜きは時間で決まるので、さっと引く線の速さにして効きを見やすくする
    static func shakySamples(width: Double, centerY: Double, amplitude: Double) -> [StrokeInput] {
        let x0 = width * 0.06, x1 = width * 0.94
        let rate = 240.0, duration = 0.55
        let n = Int(duration * rate)
        return (0...n).map { i in
            let u = Double(i) / Double(n), t = Double(i) / rate
            let shakeY = 3 * sin(2 * .pi * 15 * t) + 1.5 * sin(2 * .pi * 23 * t + 1)
            let shakeX = 1.5 * sin(2 * .pi * 13 * t + 2)
            var p = (0.38..<0.56).contains(u) ? 0.2 : 0.92
            p += 0.08 * sin(2 * .pi * 21 * t)
            return StrokeInput(x: x0 + (x1 - x0) * u + shakeX, y: centerY - amplitude * sin(2 * .pi * u) + shakeY, pressure: p, time: t)
        }
    }
}
