import CoreGraphics
import Foundation

/// ブラシの設定の見本（ブラシの詳細に出す）。本物のブラシの処理で、筆圧を上げて下げる S 字のストロークを描く
/// 画面の Editor には触らないので、別のスレッドから呼んでよい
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
    public static func stroke(_ brush: BrushSettings, eraser: Bool, tips: [BrushTip], width: Int, height: Int,
                              color: SIMD3<Float>) -> (image: CGImage, scale: Double)? {
        let ed = Editor(width: width, height: height)
        for tip in tips { ed.addTip(tip) }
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

    /// 手ブレ補正・筆圧のならし・抜きの効きを見せる絵。
    /// じゃかじゃかと素早く往復させた同じ動きを、上は補正なし、下は今の設定で描く
    public static func handling(_ brush: BrushSettings, tips: [BrushTip], width: Int, height: Int, color: SIMD3<Float>) -> CGImage? {
        let ed = Editor(width: width, height: height)
        for tip in tips { ed.addTip(tip) }
        ed.tool = .brush
        ed.mainColor = color
        // 線の形だけを見せるので、消しゴムや色混ぜなどでも普通のブラシとして描く。太さは差が分かる範囲に収める
        var b = brush
        b.kind = .brush
        b.mixEnabled = false
        b.blurAmount = 0
        b.warpPush = 0; b.warpRadial = 0; b.warpTwist = 0
        b.size = min(max(b.size, Float(height) * 0.035), Float(height) * 0.055)
        var raw = b
        raw.smoothing = 0
        raw.pressureSmoothing = 0
        raw.liftTaper = 0
        raw.pressureSlope = 2
        for (i, setting) in [raw, b].enumerated() {
            ed.currentBrush = setting
            let samples = scribbleSamples(width: Double(width), centerY: Double(height) * (i == 0 ? 0.29 : 0.79), amplitude: Double(height) * 0.15)
            // 画面には半分の大きさで出すので、手ブレ補正の速さの基準（画面上の速さ）もそれに合わせる
            guard ed.beginStroke(samples[0], usePressure: true, zoom: 0.5) else { return nil }
            for s in samples.dropFirst() { ed.continueStroke(s) }
            ed.endStroke()
        }
        return ed.flattenedImage()
    }

    /// 筆圧カーブの試し描きの 1 本。筆圧はペンから来たままの値で、カーブは描くときに通す
    public struct TrialStroke: Sendable {
        public var samples: [StrokeInput]
        /// ペンで描いた線か（マウスと指の線には筆圧もカーブも効かない）
        public var isPen: Bool

        public init(samples: [StrokeInput], isPen: Bool) {
            self.samples = samples
            self.isPen = isPen
        }
    }

    /// 筆圧カーブの試し描きを、今のブラシで描いた絵。座標は画面の点で、scale 倍の画素で描く
    public static func trial(_ brush: BrushSettings, strokes: [TrialStroke], curve: PressureCurve, tips: [BrushTip],
                             width: Int, height: Int, scale: Int, color: SIMD3<Float>) -> CGImage? {
        let ed = Editor(width: width * scale, height: height * scale)
        for tip in tips { ed.addTip(tip) }
        ed.tool = .brush
        ed.mainColor = color
        // 筆圧の効きだけを見せるので、消しゴムや色混ぜなどでも普通のブラシとして描く。太さは欄に収まる範囲にする
        var b = brush
        b.kind = .brush
        b.mixEnabled = false
        b.blurAmount = 0
        b.warpPush = 0; b.warpRadial = 0; b.warpTwist = 0
        b.size = min(max(b.size, 3), Float(height) * 0.25) * Float(scale)
        ed.currentBrush = b
        for stroke in strokes {
            let samples = stroke.samples.map {
                StrokeInput(x: $0.x * Double(scale), y: $0.y * Double(scale),
                            pressure: stroke.isPen ? curve.apply(to: $0.pressure) : 1, time: $0.time)
            }
            guard let first = samples.first, ed.beginStroke(first, usePressure: stroke.isPen, zoom: 1 / Double(scale)) else { continue }
            for s in samples.dropFirst() { ed.continueStroke(s) }
            ed.endStroke()
        }
        return ed.flattenedImage()
    }

    /// まだ何も試していないときに出す線（だんだん強く押して、だんだん離す）
    public static func trialSample(width: Double, height: Double) -> TrialStroke {
        let n = 80
        return TrialStroke(samples: (0...n).map { i in
            let u = Double(i) / Double(n)
            return StrokeInput(x: width * (0.08 + 0.84 * u), y: height * (0.5 - 0.12 * sin(2 * .pi * u)),
                               pressure: max(0.01, 1 - abs(2 * u - 1)), time: u * 0.8)
        }, isPen: true)
    }

    /// じゃかじゃかと上下に往復させる手の動き（毎回同じ）。いきなり強く入り、下ろすときは強く、上げるときは弱く、強いまま離す。
    /// 往復の高さは少しばらつかせ、細かい手の震えも足す
    static func scribbleSamples(width: Double, centerY: Double, amplitude: Double) -> [StrokeInput] {
        let x0 = width * 0.08, x1 = width * 0.9
        let rate = 240.0, duration = 2.2
        /// 上げ下げの回数。奇数にして、強く下ろして終わる
        let legs = 23
        let heights = [1.0, 0.85, 1.1, 0.95, 0.8, 1.05, 0.9]
        let n = Int(duration * rate)
        return (0...n).map { i in
            let u = Double(i) / Double(n), t = Double(i) / rate
            let leg = min(Int(u * Double(legs)), legs - 1)
            let v = u * Double(legs) - Double(leg)
            func turn(_ k: Int) -> Double { (k.isMultiple(of: 2) ? -1 : 1) * heights[k % heights.count] }
            // 折り返しの前後で少し遅くなる
            let e = v + 0.6 * (v * v * (3 - 2 * v) - v)
            let y = turn(leg) + (turn(leg + 1) - turn(leg)) * e
            let shakeY = 1.4 * sin(2 * .pi * 19 * t), shakeX = 2 * sin(2 * .pi * 16 * t + 2)
            // 下ろすときは左下へ、上げるときは右上へ（斜めの往復）
            let x = x0 + (x1 - x0) * u - y * amplitude * 0.35 + shakeX
            return StrokeInput(x: x, y: centerY + y * amplitude + shakeY, pressure: leg.isMultiple(of: 2) ? 0.92 : 0.35, time: t)
        }
    }
}
