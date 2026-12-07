import Foundation

public enum FillReference: String, CaseIterable, Codable, Sendable {
    case currentLayer
    case allLayers
    case referenceLayers

    public var displayName: String {
        switch self {
        case .currentLayer: return L("編集レイヤーのみ参照")
        case .allLayers: return L("他レイヤーを参照")
        case .referenceLayers: return L("参照レイヤーを参照")
        }
    }
}

public struct FillSettings: Codable, Equatable, Sendable {
    public var reference: FillReference = .allLayers
    /// 色の許容誤差 0...1
    public var tolerance: Float = 0.1
    /// 領域拡縮 (px)
    public var expand: Int = 1
    /// 隙間閉じ (px)
    public var gapClose: Int = 0
    /// 塗りつぶし時にアルファを比較するか（透明部分を境界として扱う）
    public var contiguous = true
    public init() {}
}

/// 参照の画素をタイル 1 枚分（kTileSize 四方の premultiplied RGBA8）ずつ渡す。原稿の外は 0 にする。
/// 原稿全体の参照画像を作らずに済む（600dpi の原稿で 209MB）。いくつものスレッドから同時に呼ぶ
public typealias FillTileSource = @Sendable (TileKey, UnsafeMutablePointer<UInt8>) -> Void

public enum FloodFill {
    /// 参照画像（premultiplied RGBA8）から領域マスク (0/255) を作る
    public static func mask(reference ref: UnsafePointer<UInt8>, width w: Int, height h: Int,
                            seedX: Int, seedY: Int, tolerance: Float, contiguous: Bool = true,
                            gapClose: Int = 0) -> (mask: [UInt8], bounds: IntRect) {
        guard seedX >= 0, seedY >= 0, seedX < w, seedY < h else { return ([UInt8](repeating: 0, count: w * h), .zero) }
        let so = (seedY * w + seedX) * 4
        let seed = (Int(ref[so]), Int(ref[so + 1]), Int(ref[so + 2]), Int(ref[so + 3]))
        let thr = Int(tolerance * 255)

        // 領域内判定マップ
        var inside = [UInt8](repeating: 0, count: w * h)
        inside.withUnsafeMutableBufferPointer { ins in
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    let o = (y * w + x) * 4
                    let d = max(abs(Int(ref[o]) - seed.0), abs(Int(ref[o + 1]) - seed.1),
                                abs(Int(ref[o + 2]) - seed.2), abs(Int(ref[o + 3]) - seed.3))
                    ins[y * w + x] = d <= thr ? 1 : 0
                }
            }
        }
        return region(inside: &inside, width: w, height: h, seedX: seedX, seedY: seedY, contiguous: contiguous, gapClose: gapClose)
    }

    /// 参照をタイルごとに読んで領域マスクを作る（mask(reference:) と同じ結果）
    public static func mask(source: FillTileSource, width w: Int, height h: Int,
                            seedX: Int, seedY: Int, tolerance: Float, contiguous: Bool = true,
                            gapClose: Int = 0) -> (mask: [UInt8], bounds: IntRect) {
        guard seedX >= 0, seedY >= 0, seedX < w, seedY < h else { return ([UInt8](repeating: 0, count: w * h), .zero) }
        let seedKey = TileKey(x: seedX / kTileSize, y: seedY / kTileSize)
        let probe = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 4)
        probe.initialize(repeating: 0, count: kTilePixelCount * 4)
        source(seedKey, probe)
        let so = ((seedY % kTileSize) * kTileSize + seedX % kTileSize) * 4
        let seed = (Int(probe[so]), Int(probe[so + 1]), Int(probe[so + 2]), Int(probe[so + 3]))
        probe.deallocate()
        let thr = Int(tolerance * 255)
        let keys = IntRect(x: 0, y: 0, width: w, height: h).tileKeys
        var inside = [UInt8](repeating: 0, count: w * h)
        inside.withUnsafeMutableBufferPointer { ins in
            let base = UInt(bitPattern: ins.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: keys.count) { i in
                let key = keys[i]
                let px = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 4)
                defer { px.deallocate() }
                px.initialize(repeating: 0, count: kTilePixelCount * 4)
                source(key, px)
                let out = UnsafeMutablePointer<UInt8>(bitPattern: base)!
                let x0 = key.x * kTileSize, y0 = key.y * kTileSize
                for y in y0..<min(y0 + kTileSize, h) {
                    for x in x0..<min(x0 + kTileSize, w) {
                        let o = ((y - y0) * kTileSize + (x - x0)) * 4
                        let d = max(abs(Int(px[o]) - seed.0), abs(Int(px[o + 1]) - seed.1),
                                    abs(Int(px[o + 2]) - seed.2), abs(Int(px[o + 3]) - seed.3))
                        out[y * w + x] = d <= thr ? 1 : 0
                    }
                }
            }
        }
        return region(inside: &inside, width: w, height: h, seedX: seedX, seedY: seedY, contiguous: contiguous, gapClose: gapClose)
    }

    /// 領域内判定マップ（1 = 種の色に近い）から、種につながる所（contiguous でなければ全部）のマスク（0/255）を作る。
    /// 判定マップをその場で書き換えてマスクにする（原稿の大きさの配列を 1 つ減らす。600dpi で 52MB）。
    /// 途中の値: 0 = 外、1 = 中でまだ塗っていない、2 = 塗った
    private static func region(inside b: inout [UInt8], width w: Int, height h: Int, seedX: Int, seedY: Int,
                               contiguous: Bool, gapClose: Int) -> (mask: [UInt8], bounds: IntRect) {
        // 隙間閉じ: 境界（領域外）を膨張させてから塗り、後で戻す
        var walls: [UInt8]? = nil
        if gapClose > 0 {
            var outside = b.map { 1 - $0 }
            dilate(&outside, w, h, radius: gapClose, value: 1)
            walls = outside
        }
        var minX = w, minY = h, maxX = -1, maxY = -1
        if !contiguous {
            for i in 0..<(w * h) where b[i] != 0 {
                b[i] = 2
                let x = i % w, y = i / w
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        } else {
            b.withUnsafeMutableBufferPointer { m in
                let seedIdx = seedY * w + seedX
                if m[seedIdx] == 0 { return }
                var stack: [(Int, Int)] = [(seedX, seedY)]
                // 種の位置が壁に埋もれた場合は隙間閉じを使わない
                let useWalls = walls.map { $0[seedIdx] == 0 } ?? false
                @inline(__always) func ok2(_ x: Int, _ y: Int) -> Bool {
                    let i = y * w + x
                    if m[i] != 1 { return false }
                    if useWalls, let walls, walls[i] != 0 { return false }
                    return true
                }
                while let (sx, sy) = stack.popLast() {
                    if !ok2(sx, sy) { continue }
                    var x0 = sx
                    while x0 > 0 && ok2(x0 - 1, sy) { x0 -= 1 }
                    var x1 = sx
                    while x1 < w - 1 && ok2(x1 + 1, sy) { x1 += 1 }
                    for x in x0...x1 { m[sy * w + x] = 2 }
                    minX = min(minX, x0); maxX = max(maxX, x1); minY = min(minY, sy); maxY = max(maxY, sy)
                    for ny in [sy - 1, sy + 1] where ny >= 0 && ny < h {
                        var x = x0
                        while x <= x1 {
                            if ok2(x, ny) {
                                stack.append((x, ny))
                                while x <= x1 && ok2(x, ny) { x += 1 }
                            } else {
                                x += 1
                            }
                        }
                    }
                }
            }
            if let _ = walls, maxX >= 0 {
                // 壁で削られた分を元の領域内で戻す
                var grown = b.map { $0 == 2 ? UInt8(255) : 0 }
                dilate(&grown, w, h, radius: gapClose, value: 255)
                for i in 0..<(w * h) where grown[i] != 0 && b[i] != 0 {
                    b[i] = 2
                }
                minX = max(0, minX - gapClose); minY = max(0, minY - gapClose)
                maxX = min(w - 1, maxX + gapClose); maxY = min(h - 1, maxY + gapClose)
            }
        }
        // 塗った所を 255、ほかを 0 にする
        b.withUnsafeMutableBufferPointer { m in
            let base = UInt(bitPattern: m.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let row = UnsafeMutablePointer<UInt8>(bitPattern: base)! + y * w
                for x in 0..<w { row[x] = row[x] == 2 ? 255 : 0 }
            }
        }
        if maxX < 0 { return (b, .zero) }
        return (b, IntRect(minX: minX, minY: minY, maxX: maxX + 1, maxY: maxY + 1))
    }

    /// 正方形の膨張（0 以外を value に広げる）
    public static func dilate(_ m: inout [UInt8], _ w: Int, _ h: Int, radius r: Int, value: UInt8) {
        guard r > 0 else { return }
        var tmp = [UInt8](repeating: 0, count: w * h)
        // 横方向
        m.withUnsafeBufferPointer { src in
            tmp.withUnsafeMutableBufferPointer { dst in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    var left = [Int](repeating: 0, count: w)
                    var d = 1 << 30
                    for x in 0..<w {
                        d = src[y * w + x] != 0 ? 0 : d + 1
                        left[x] = d
                    }
                    d = 1 << 30
                    for x in stride(from: w - 1, through: 0, by: -1) {
                        d = src[y * w + x] != 0 ? 0 : d + 1
                        dst[y * w + x] = min(left[x], d) <= r ? value : 0
                    }
                }
            }
        }
        // 縦方向
        m.withUnsafeMutableBufferPointer { dst in
            tmp.withUnsafeBufferPointer { src in
                DispatchQueue.concurrentPerform(iterations: w) { x in
                    var up = [Int](repeating: 0, count: h)
                    var d = 1 << 30
                    for y in 0..<h {
                        d = src[y * w + x] != 0 ? 0 : d + 1
                        up[y] = d
                    }
                    d = 1 << 30
                    for y in stride(from: h - 1, through: 0, by: -1) {
                        d = src[y * w + x] != 0 ? 0 : d + 1
                        dst[y * w + x] = min(up[y], d) <= r ? value : 0
                    }
                }
            }
        }
    }

    /// 収縮
    public static func erode(_ m: inout [UInt8], _ w: Int, _ h: Int, radius r: Int) {
        guard r > 0 else { return }
        var inv = m.map { $0 == 0 ? UInt8(255) : 0 }
        dilate(&inv, w, h, radius: r, value: 255)
        for i in 0..<(w * h) { m[i] = inv[i] != 0 ? 0 : 255 }
    }
}
