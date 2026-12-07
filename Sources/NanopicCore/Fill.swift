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
    /// 参照画像（原稿全体の premultiplied RGBA8）から領域マスク (0/255) を作る
    public static func region(reference ref: UnsafePointer<UInt8>, width w: Int, height h: Int,
                              seedX: Int, seedY: Int, tolerance: Float, contiguous: Bool = true,
                              gapClose: Int = 0) -> SelectionMask {
        let base = UInt(bitPattern: ref)
        return region(source: { key, out in
            let ref = UnsafePointer<UInt8>(bitPattern: base)!
            let r = key.rect.intersection(IntRect(x: 0, y: 0, width: w, height: h))
            for y in r.minY..<r.maxY {
                (out + ((y - key.y * kTileSize) * kTileSize + r.minX - key.x * kTileSize) * 4)
                    .update(from: ref + (y * w + r.minX) * 4, count: r.width * 4)
            }
        }, width: w, height: h, seedX: seedX, seedY: seedY, tolerance: tolerance, contiguous: contiguous, gapClose: gapClose)
    }

    /// 参照をタイルごとに読んで、種につながる所（contiguous でなければ種の色に近い所全部）のマスク (0/255) を作る。
    /// 原稿の大きさの配列を作らない: 種の色に近いか・隙間閉じの壁は 1 画素 1 ビット（全部同じタイルは印だけ）で持ち、
    /// 塗り広げはタイルごとに行って、端まで届いたら隣のタイルに引き継ぐ
    public static func region(source: FillTileSource, width w: Int, height h: Int,
                              seedX: Int, seedY: Int, tolerance: Float, contiguous: Bool = true,
                              gapClose: Int = 0) -> SelectionMask {
        guard seedX >= 0, seedY >= 0, seedX < w, seedY < h else { return .empty(width: w, height: h) }
        let seedKey = TileKey(x: seedX / kTileSize, y: seedY / kTileSize)
        let probe = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 4)
        probe.initialize(repeating: 0, count: kTilePixelCount * 4)
        source(seedKey, probe)
        let so = ((seedY % kTileSize) * kTileSize + seedX % kTileSize) * 4
        let seed = (Int(probe[so]), Int(probe[so + 1]), Int(probe[so + 2]), Int(probe[so + 3]))
        probe.deallocate()
        let thr = Int(tolerance * 255)
        let canvas = IntRect(x: 0, y: 0, width: w, height: h)

        // 種の色に近いか（1 = 近い）
        let inside = BitTiles(width: w, height: h) { key, out in
            let px = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 4)
            defer { px.deallocate() }
            px.initialize(repeating: 0, count: kTilePixelCount * 4)
            source(key, px)
            let r = key.rect.intersection(canvas)
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let i = y * kTileSize + x, o = i * 4
                    let d = max(abs(Int(px[o]) - seed.0), abs(Int(px[o + 1]) - seed.1),
                                abs(Int(px[o + 2]) - seed.2), abs(Int(px[o + 3]) - seed.3))
                    out[i] = d <= thr ? 1 : 0
                }
            }
        }
        if !contiguous {
            let tiles = SelectionMask.build(width: w, height: h, keys: canvas.tileKeys) { key, p in
                inside.decode(key, into: p, value: 255)
            }
            return SelectionMask(width: w, height: h, tiles: tiles)
        }
        guard inside.test(seedX, seedY) else { return .empty(width: w, height: h) }

        // 隙間閉じ: 境界（領域外）を膨張させた壁。種が壁に埋もれたら壁を使わない
        var walls: BitTiles? = nil
        if gapClose > 0 {
            walls = BitTiles(width: w, height: h) { key, out in
                dilateTile(key, radius: gapClose, width: w, height: h, value: 1, into: out) { k, t in
                    inside.decode(k, into: t, value: 1, invert: true)
                }
            }
        }
        let useWalls = walls.map { !$0.test(seedX, seedY) } ?? false

        // 塗り広げ。タイルごとの途中の値: 0 = 通れない、1 = 通れる、2 = 前に塗った、3 = 今回塗った
        var filled: [TileKey: MaskTile] = [:]
        var pending: [TileKey: [Int32]] = [seedKey: [Int32((seedY % kTileSize) * kTileSize + seedX % kTileSize)]]
        var order: [TileKey] = [seedKey]
        let st = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount)
        let wallBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount)
        defer { st.deallocate(); wallBuf.deallocate() }
        let S = kTileSize
        while let key = order.popLast() {
            guard let seeds = pending.removeValue(forKey: key) else { continue }
            let done = filled[key].map { t in t.p.map { UnsafePointer($0) } }   // nil = まだ、.some(nil) = 全部塗った
            if case .some(nil) = done { continue }
            inside.decode(key, into: st, value: 1)
            if useWalls, let walls {
                walls.decode(key, into: wallBuf, value: 1)
                for i in 0..<kTilePixelCount where wallBuf[i] != 0 { st[i] = 0 }
            }
            if case .some(let p?) = done {
                for i in 0..<kTilePixelCount where p[i] != 0 { st[i] = 2 }
            }
            var stack: [(Int, Int)] = []
            for s in seeds where st[Int(s)] == 1 { stack.append((Int(s) % S, Int(s) / S)) }
            if stack.isEmpty { continue }
            @inline(__always) func ok(_ x: Int, _ y: Int) -> Bool { st[y * S + x] == 1 }
            while let (sx, sy) = stack.popLast() {
                if !ok(sx, sy) { continue }
                var x0 = sx
                while x0 > 0 && ok(x0 - 1, sy) { x0 -= 1 }
                var x1 = sx
                while x1 < S - 1 && ok(x1 + 1, sy) { x1 += 1 }
                for x in x0...x1 { st[sy * S + x] = 3 }
                for ny in [sy - 1, sy + 1] where ny >= 0 && ny < S {
                    var x = x0
                    while x <= x1 {
                        if ok(x, ny) {
                            stack.append((x, ny))
                            while x <= x1 && ok(x, ny) { x += 1 }
                        } else {
                            x += 1
                        }
                    }
                }
            }
            // 端まで塗った所は、隣のタイルの向かいの画素から続ける
            func pass(_ nk: TileKey, _ locals: [Int32]) {
                guard !locals.isEmpty, nk.x >= 0, nk.y >= 0, nk.x * S < w, nk.y * S < h else { return }
                if pending[nk] == nil { order.append(nk); pending[nk] = locals } else { pending[nk]! += locals }
            }
            var l: [Int32] = [], r: [Int32] = [], t: [Int32] = [], b: [Int32] = []
            for i in 0..<S {
                if st[i * S] == 3 { l.append(Int32(i * S + S - 1)) }
                if st[i * S + S - 1] == 3 { r.append(Int32(i * S)) }
                if st[i] == 3 { t.append(Int32((S - 1) * S + i)) }
                if st[(S - 1) * S + i] == 3 { b.append(Int32(i)) }
            }
            pass(TileKey(x: key.x - 1, y: key.y), l)
            pass(TileKey(x: key.x + 1, y: key.y), r)
            pass(TileKey(x: key.x, y: key.y - 1), t)
            pass(TileKey(x: key.x, y: key.y + 1), b)
            let out = SelectionMask.blankTile()
            for i in 0..<kTilePixelCount where st[i] >= 2 { out[i] = 255 }
            filled[key] = SelectionMask.make(key, out, width: w, height: h)
        }
        var mask = SelectionMask(width: w, height: h, tiles: filled)
        if gapClose > 0 && !mask.isEmpty {
            // 壁で削られた分を元の領域内で戻す
            let grown = mask.dilated(radius: gapClose)
            let tiles = SelectionMask.build(width: w, height: h, keys: Array(grown.tiles.keys)) { key, p in
                inside.decode(key, into: p, value: 255)
                if let g = grown.tilePointer(key) {
                    for i in 0..<kTilePixelCount where g[i] == 0 { p[i] = 0 }
                }
            }
            mask = SelectionMask(width: w, height: h, tiles: tiles)
        }
        return mask
    }

    /// key のタイルの、radius 四方に 0 でない画素がある所を value にする。source はタイル 1 枚を 0 / 0 以外で書く（原稿の外は 0）
    static func dilateTile(_ key: TileKey, radius r: Int, width w: Int, height h: Int, value: UInt8,
                           into out: UnsafeMutablePointer<UInt8>,
                           source: (TileKey, UnsafeMutablePointer<UInt8>) -> Void) {
        let S = kTileSize
        let win = key.rect.insetBy(-r)
        let ww = win.width, wh = win.height
        var buf = [UInt8](repeating: 0, count: ww * wh)
        let tile = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount)
        defer { tile.deallocate() }
        buf.withUnsafeMutableBufferPointer { b in
            let canvasWin = win.intersection(IntRect(x: 0, y: 0, width: w, height: h))
            for k in canvasWin.tileKeys {
                tile.initialize(repeating: 0, count: kTilePixelCount)
                source(k, tile)
                let tr = k.rect.intersection(canvasWin)
                for y in tr.minY..<tr.maxY {
                    (b.baseAddress! + (y - win.minY) * ww + (tr.minX - win.minX))
                        .update(from: tile + (y - k.y * S) * S + (tr.minX - k.x * S), count: tr.width)
                }
            }
        }
        // 横: 各行で、真ん中の列の左右 r 以内に 0 でない画素があるか
        var hrow = [UInt8](repeating: 0, count: wh * S)
        var prefix = [Int](repeating: 0, count: max(ww, wh) + 1)
        for y in 0..<wh {
            for x in 0..<ww { prefix[x + 1] = prefix[x] + (buf[y * ww + x] != 0 ? 1 : 0) }
            for cx in 0..<S {
                let c = cx + r
                hrow[y * S + cx] = prefix[min(ww, c + r + 1)] - prefix[max(0, c - r)] > 0 ? 1 : 0
            }
        }
        // 縦
        for cx in 0..<S {
            for y in 0..<wh { prefix[y + 1] = prefix[y] + Int(hrow[y * S + cx]) }
            for cy in 0..<S {
                let c = cy + r
                out[cy * S + cx] = prefix[min(wh, c + r + 1)] - prefix[max(0, c - r)] > 0 ? value : 0
            }
        }
        // 原稿の外は 0
        let cr = key.rect.intersection(IntRect(x: 0, y: 0, width: w, height: h))
        if cr.width < S || cr.height < S {
            for y in 0..<S {
                for x in 0..<S where x >= cr.width || y >= cr.height { out[y * S + x] = 0 }
            }
        }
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
}

/// 原稿全体の 1 画素 1 ビットの印。タイルごとに、全部 0・全部 1 なら印だけ、混ざっていればビットで持つ（600dpi の原稿で最大 6.5MB）
final class BitTiles: @unchecked Sendable {
    let width: Int, height: Int
    let tilesX: Int, tilesY: Int
    /// 0 = 全部 0、1 = 全部 1（原稿の内側の画素が）、2 = bits
    private var kinds: [UInt8]
    private var bits: [UnsafeMutablePointer<UInt64>?]
    private static let words = kTilePixelCount / 64

    /// fill はタイル 1 枚（0 で埋めてある）の原稿の内側の画素に 0 / 0 以外を書く。タイルごとに並列に呼ぶ
    init(width w: Int, height h: Int, _ fill: (TileKey, UnsafeMutablePointer<UInt8>) -> Void) {
        width = w; height = h
        tilesX = (w + kTileSize - 1) / kTileSize
        tilesY = (h + kTileSize - 1) / kTileSize
        let n = tilesX * tilesY
        var kinds = [UInt8](repeating: 0, count: n)
        var bits = [UnsafeMutablePointer<UInt64>?](repeating: nil, count: n)
        let tx = tilesX
        kinds.withUnsafeMutableBufferPointer { kp in
            bits.withUnsafeMutableBufferPointer { bp in
                let kb = UInt(bitPattern: kp.baseAddress!), bb = UInt(bitPattern: bp.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: n) { i in
                    let key = TileKey(x: i % tx, y: i / tx)
                    let t = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount)
                    defer { t.deallocate() }
                    t.initialize(repeating: 0, count: kTilePixelCount)
                    fill(key, t)
                    let r = key.rect.intersection(IntRect(x: 0, y: 0, width: w, height: h))
                    var count = 0
                    for y in 0..<r.height {
                        for x in 0..<r.width where t[y * kTileSize + x] != 0 { count += 1 }
                    }
                    let kind: UInt8
                    if count == 0 { kind = 0 } else if count == r.area { kind = 1 } else {
                        kind = 2
                        let b = UnsafeMutablePointer<UInt64>.allocate(capacity: Self.words)
                        b.initialize(repeating: 0, count: Self.words)
                        for y in 0..<r.height {
                            for x in 0..<r.width where t[y * kTileSize + x] != 0 {
                                let j = y * kTileSize + x
                                b[j >> 6] |= 1 << UInt64(j & 63)
                            }
                        }
                        UnsafeMutablePointer<UnsafeMutablePointer<UInt64>?>(bitPattern: bb)![i] = b
                    }
                    UnsafeMutablePointer<UInt8>(bitPattern: kb)![i] = kind
                }
            }
        }
        self.kinds = kinds
        self.bits = bits
    }

    deinit { for b in bits { b?.deallocate() } }

    @inline(__always) func test(_ x: Int, _ y: Int) -> Bool {
        guard x >= 0, y >= 0, x < width, y < height else { return false }
        let i = (y / kTileSize) * tilesX + x / kTileSize
        switch kinds[i] {
        case 0: return false
        case 1: return true
        default:
            let j = (y % kTileSize) * kTileSize + x % kTileSize
            return bits[i]![j >> 6] & (1 << UInt64(j & 63)) != 0
        }
    }

    /// タイル 1 枚を書く: 印のある（invert なら、ない）原稿の内側の画素を value、ほかを 0
    func decode(_ key: TileKey, into out: UnsafeMutablePointer<UInt8>, value: UInt8, invert: Bool = false) {
        out.initialize(repeating: 0, count: kTilePixelCount)
        guard key.x >= 0, key.y >= 0, key.x < tilesX, key.y < tilesY else { return }
        let i = key.y * tilesX + key.x
        let r = key.rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
        let kind = kinds[i]
        if kind != 2 {
            guard (kind == 1) != invert else { return }
            for y in 0..<r.height { (out + y * kTileSize).update(repeating: value, count: r.width) }
            return
        }
        let b = bits[i]!
        for y in 0..<r.height {
            for x in 0..<r.width {
                let j = y * kTileSize + x
                if (b[j >> 6] & (1 << UInt64(j & 63)) != 0) != invert { out[j] = value }
            }
        }
    }
}

extension SelectionMask {
    /// 0 でない画素を、radius 四方に 255 で広げる（正方形の膨張）
    public func dilated(radius r: Int) -> SelectionMask {
        guard r > 0, !isEmpty else { return self }
        let canvas = IntRect(x: 0, y: 0, width: width, height: height)
        let keys = bounds.insetBy(-r).intersection(canvas).tileKeys.filter { key in
            // 近くにタイルがあるものだけ
            let near = key.rect.insetBy(-r).intersection(canvas)
            return near.tileKeys.contains { tiles[$0] != nil }
        }
        let tiles = SelectionMask.build(width: width, height: height, keys: keys) { key, p in
            if self.tiles[key] === MaskTile.full {
                p.update(repeating: 255, count: kTilePixelCount)
                return
            }
            FloodFill.dilateTile(key, radius: r, width: width, height: height, value: 255, into: p) { k, t in
                guard let tp = tilePointer(k) else {
                    t.update(repeating: 1, count: kTilePixelCount)
                    return
                }
                t.update(from: tp, count: kTilePixelCount)
            }
        }
        return SelectionMask(width: width, height: height, tiles: tiles)
    }

    /// 0 でない画素のうち、radius 四方（原稿の内側）に 0 の画素がない所だけ 255 にする（正方形の収縮）
    public func eroded(radius r: Int) -> SelectionMask {
        guard r > 0, !isEmpty else { return self }
        let canvas = IntRect(x: 0, y: 0, width: width, height: height)
        let tiles = SelectionMask.build(width: width, height: height, keys: Array(self.tiles.keys)) { key, p in
            FloodFill.dilateTile(key, radius: r, width: width, height: height, value: 1, into: p) { k, t in
                let tp = tilePointer(k)
                let cr = k.rect.intersection(canvas)
                for y in 0..<cr.height {
                    for x in 0..<cr.width {
                        let i = y * kTileSize + x
                        t[i] = (tp?[i] ?? 255) == 0 ? 1 : 0
                    }
                }
            }
            let cr = key.rect.intersection(canvas)
            for y in 0..<kTileSize {
                for x in 0..<kTileSize {
                    let i = y * kTileSize + x
                    p[i] = x < cr.width && y < cr.height && p[i] == 0 ? 255 : 0
                }
            }
        }
        return SelectionMask(width: width, height: height, tiles: tiles)
    }
}
