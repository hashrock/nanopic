import CoreGraphics
import Foundation

/// 表示用のかたまり（512×512 テクセル）の番号。level の段では 1 テクセルが 2^level × 2^level のキャンバスの画素
public struct DisplayChunkKey: Hashable, Sendable {
    public var level: Int
    public var x: Int
    public var y: Int

    public init(level: Int, x: Int, y: Int) {
        self.level = level
        self.x = x
        self.y = y
    }

    /// かたまりが覆うキャンバスの範囲（原稿の外にはみ出すこともある）
    public var canvasRect: IntRect {
        let s = DisplayTiling.chunkSize << level
        return IntRect(x: x * s, y: y * s, width: s, height: s)
    }
}

/// 表示を、見えている所だけ・倍率に合った細かさで持つための計算（MetalRenderer が使う）。
/// 原稿全体の合成画像を持たないので、600dpi の原稿でも表示のメモリは画面の大きさで決まる
public enum DisplayTiling {
    public static let chunkSize = 512
    /// 全体を見るための段（いつも持っておく）は、長い辺がこれ以下になる段
    public static let overviewMaxSide = 2048

    /// 全体を見るための段。小さい原稿は 0（全部を等倍で持つ）
    public static func overviewLevel(width: Int, height: Int) -> Int {
        var l = 0
        while max(width, height) >> l > overviewMaxSide { l += 1 }
        return l
    }

    /// 画面の 1 画素あたりのキャンバスの画素数から段を選ぶ（テクセルが画面の画素の 1〜2 倍になる段。あとはミップマップ）
    public static func level(canvasPixelsPerScreenPixel r: Double, overview: Int) -> Int {
        guard r > 1, r.isFinite else { return 0 }
        return min(overview, Int(floor(log2(r))))
    }

    /// rect に重なる、その段のかたまり（原稿の中だけ）
    public static func keys(level: Int, covering rect: IntRect, docWidth: Int, docHeight: Int) -> [DisplayChunkKey] {
        let r = rect.intersection(IntRect(x: 0, y: 0, width: docWidth, height: docHeight))
        if r.isEmpty { return [] }
        let s = chunkSize << level
        var out: [DisplayChunkKey] = []
        for y in (r.minY / s)...((r.maxY - 1) / s) {
            for x in (r.minX / s)...((r.maxX - 1) / s) {
                out.append(DisplayChunkKey(level: level, x: x, y: y))
            }
        }
        return out
    }

    /// rect を 2^level の倍数に広げる
    public static func align(_ rect: IntRect, level: Int) -> IntRect {
        let n = 1 << level
        let x0 = (rect.minX >> level) << level, y0 = (rect.minY >> level) << level
        let x1 = ((rect.maxX + n - 1) >> level) << level, y1 = ((rect.maxY + n - 1) >> level) << level
        return IntRect(minX: x0, minY: y0, maxX: x1, maxY: y1)
    }

    /// 合成し直す範囲を、一時バッファが大きくなりすぎない片に分ける（片は 2048 の格子にそろえるので、どの段にもそろう）
    public static func pieces(_ rect: IntRect, size: Int = 2048) -> [IntRect] {
        if rect.isEmpty { return [] }
        var out: [IntRect] = []
        let gx0 = Int(floor(Double(rect.minX) / Double(size))), gy0 = Int(floor(Double(rect.minY) / Double(size)))
        let gx1 = Int(floor(Double(rect.maxX - 1) / Double(size))), gy1 = Int(floor(Double(rect.maxY - 1) / Double(size)))
        for gy in gy0...gy1 {
            for gx in gx0...gx1 {
                let p = IntRect(x: gx * size, y: gy * size, width: size, height: size).intersection(rect)
                if !p.isEmpty { out.append(p) }
            }
        }
        return out
    }

    /// 合成した画素（src: region の RGBA8 premultiplied、行は region.width 画素）を、かたまりのテクセルに縮める。
    /// region は 2^level にそろっていること。書いたテクセルの範囲（かたまりの中の座標）と、その画素を返す
    public static func downsample(_ src: UnsafePointer<UInt8>, region: IntRect, into key: DisplayChunkKey)
        -> (texels: IntRect, pixels: [UInt8])? {
        let r = region.intersection(key.canvasRect)
        if r.isEmpty { return nil }
        let l = key.level, n = 1 << l
        let origin = key.canvasRect
        let tx0 = (r.minX - origin.minX) >> l, ty0 = (r.minY - origin.minY) >> l
        let tw = (r.width + n - 1) >> l, th = (r.height + n - 1) >> l
        var out = [UInt8](repeating: 0, count: tw * th * 4)
        let stride = region.width
        let shift = 2 * l
        out.withUnsafeMutableBufferPointer { o in
            for ty in 0..<th {
                let sy0 = r.minY + ty * n - region.minY
                for tx in 0..<tw {
                    let sx0 = r.minX + tx * n - region.minX
                    var s0 = 0, s1 = 0, s2 = 0, s3 = 0
                    for dy in 0..<n {
                        let sy = sy0 + dy
                        if sy >= region.height { break }
                        var p = src + (sy * stride + sx0) * 4
                        for dx in 0..<n {
                            if sx0 + dx >= region.width { break }
                            s0 += Int(p[0]); s1 += Int(p[1]); s2 += Int(p[2]); s3 += Int(p[3])
                            p += 4
                        }
                    }
                    let d = (ty * tw + tx) * 4
                    let half = (1 << shift) >> 1
                    o[d] = UInt8((s0 + half) >> shift); o[d + 1] = UInt8((s1 + half) >> shift)
                    o[d + 2] = UInt8((s2 + half) >> shift); o[d + 3] = UInt8((s3 + half) >> shift)
                }
            }
        }
        return (IntRect(x: tx0, y: ty0, width: tw, height: th), out)
    }

    /// 画面に見えているキャンバスの範囲（canvasToView の逆で画面の四隅を写した外接矩形。少し余裕を持たせる）
    public static func visibleCanvasRect(viewSize: CGSize, canvasToView: CGAffineTransform, margin: Double = 2) -> IntRect {
        let inv = canvasToView.inverted()
        let pts = [CGPoint.zero, CGPoint(x: viewSize.width, y: 0), CGPoint(x: 0, y: viewSize.height),
                   CGPoint(x: viewSize.width, y: viewSize.height)].map { $0.applying(inv) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max(),
              minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite else { return .zero }
        return IntRect(minX: Int(floor(minX - margin)), minY: Int(floor(minY - margin)),
                       maxX: Int(ceil(maxX + margin)), maxY: Int(ceil(maxY + margin)))
    }
}
