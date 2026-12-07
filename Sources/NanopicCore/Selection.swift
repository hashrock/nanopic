import CoreGraphics
import Foundation

public enum SelectionOp: Sendable {
    case replace, add, subtract, intersect
}

/// 選択範囲のタイル 1 枚（kTileSize 四方の 8bit）。作ったあとは書き換えない（いくつもの選択範囲・取り消しの記録で共有する）
public final class MaskTile: @unchecked Sendable {
    /// nil = 全部 255
    let p: UnsafeMutablePointer<UInt8>?

    init(owning p: UnsafeMutablePointer<UInt8>?) { self.p = p }
    deinit { p?.deallocate() }

    /// 全部 255 のタイル（原稿の内側に収まるタイルだけに使う。はみ出すタイルは原稿の外を 0 にして中身で持つ）
    public static let full = MaskTile(owning: nil)
    /// 全部 0 の画素（持っていないタイルを読むときに使う）
    static let zeros: UnsafeMutablePointer<UInt8> = {
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount)
        p.initialize(repeating: 0, count: kTilePixelCount)
        return p
    }()

    public var byteCount: Int { p == nil ? 0 : kTilePixelCount }
}

/// キャンバスサイズの 8bit 選択マスク（不変オブジェクト）。
/// タイルごとに持つ: 0 だけのタイルは持たず、255 だけのタイルは MaskTile.full を共有する（600dpi の原稿全体でも数 KB）
public final class SelectionMask: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let tiles: [TileKey: MaskTile]
    public let bounds: IntRect
    private var cachedOutline: CGPath?

    /// tiles は make(_:_:) で作ったもの（0 だけのタイルを含まない）
    init(width: Int, height: Int, tiles: [TileKey: MaskTile]) {
        self.width = width
        self.height = height
        self.tiles = tiles
        var b = IntRect.zero
        for (key, t) in tiles {
            guard let p = t.p else { b = b.union(key.rect); continue }
            // すでに分かっている範囲を広げないタイルは読み飛ばす
            if !b.isEmpty && b.minX <= key.x * kTileSize && b.minY <= key.y * kTileSize
                && b.maxX >= (key.x + 1) * kTileSize && b.maxY >= (key.y + 1) * kTileSize { continue }
            var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
            for y in 0..<kTileSize {
                let row = p + y * kTileSize
                var rowHas = false
                for x in 0..<kTileSize where row[x] != 0 {
                    if !rowHas { minX = min(minX, x); rowHas = true }
                    maxX = max(maxX, x)
                }
                if rowHas { minY = min(minY, y); maxY = y }
            }
            if minX <= maxX {
                let ox = key.x * kTileSize, oy = key.y * kTileSize
                b = b.union(IntRect(minX: ox + minX, minY: oy + minY, maxX: ox + maxX + 1, maxY: oy + maxY + 1))
            }
        }
        bounds = b
    }

    /// 原稿と同じ大きさの配列から作る
    public convenience init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height)
        let tiles = data.withUnsafeBufferPointer { p in
            Self.tiles(width: width, height: height, region: IntRect(x: 0, y: 0, width: width, height: height),
                       source: p.baseAddress!, rowBytes: width)
        }
        self.init(width: width, height: height, tiles: tiles)
    }

    public static func empty(width: Int, height: Int) -> SelectionMask {
        SelectionMask(width: width, height: height, tiles: [:])
    }

    public var isEmpty: Bool { bounds.isEmpty }

    @inline(__always) public func value(_ x: Int, _ y: Int) -> UInt8 {
        guard x >= 0, y >= 0, x < width, y < height else { return 0 }
        guard let t = tiles[TileKey(x: x / kTileSize, y: y / kTileSize)] else { return 0 }
        return t.p?[(y % kTileSize) * kTileSize + x % kTileSize] ?? 255
    }

    /// タイル 1 枚分の値（kTileSize 四方、原稿の外は 0）。nil = 全部 255
    @inline(__always) public func tilePointer(_ key: TileKey) -> UnsafePointer<UInt8>? {
        guard let t = tiles[key] else { return UnsafePointer(MaskTile.zeros) }
        return t.p.map { UnsafePointer($0) }
    }

    /// 0 でない画素の数
    public var nonzeroCount: Int {
        var n = 0
        for (key, t) in tiles {
            if let p = t.p {
                for i in 0..<kTilePixelCount where p[i] != 0 { n += 1 }
            } else {
                n += key.rect.area
            }
        }
        return n
    }

    /// 原稿と同じ大きさの配列にする（テスト・MCP 用。600dpi では 52MB になる）
    public func denseData() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height)
        for (key, _) in tiles {
            let sp = tilePointer(key)
            let r = key.rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
            for y in r.minY..<r.maxY {
                for x in r.minX..<r.maxX {
                    out[y * width + x] = sp.map { $0[(y - key.y * kTileSize) * kTileSize + x - key.x * kTileSize] } ?? 255
                }
            }
        }
        return out
    }

    // MARK: タイルを作る

    @inline(__always) static func isInterior(_ key: TileKey, _ w: Int, _ h: Int) -> Bool {
        (key.x + 1) * kTileSize <= w && (key.y + 1) * kTileSize <= h
    }

    /// 書き終えた画素（kTileSize 四方、原稿の外は 0）からタイルにする。p は持ち主になるか、解放する
    static func make(_ key: TileKey, _ p: UnsafeMutablePointer<UInt8>, width w: Int, height h: Int) -> MaskTile? {
        var any = false, all = true
        for i in 0..<kTilePixelCount {
            let v = p[i]
            if v != 0 { any = true }
            if v != 255 { all = false }
            if any && !all { break }
        }
        if !any { p.deallocate(); return nil }
        if all && isInterior(key, w, h) { p.deallocate(); return .full }
        return MaskTile(owning: p)
    }

    /// 0 で埋めた、タイル 1 枚分の画素
    static func blankTile() -> UnsafeMutablePointer<UInt8> {
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount)
        p.initialize(repeating: 0, count: kTilePixelCount)
        return p
    }

    /// region（原稿の座標）を覆う配列からタイルを作る。region の外は 0
    static func tiles(width w: Int, height h: Int, region: IntRect, source: UnsafePointer<UInt8>, rowBytes: Int) -> [TileKey: MaskTile] {
        let r = region.intersection(IntRect(x: 0, y: 0, width: w, height: h))
        var out: [TileKey: MaskTile] = [:]
        for key in r.tileKeys {
            let p = blankTile()
            let tr = key.rect.intersection(r)
            for y in tr.minY..<tr.maxY {
                let src = source + (y - region.y) * rowBytes + (tr.minX - region.x)
                let dst = p + (y - key.y * kTileSize) * kTileSize + (tr.minX - key.x * kTileSize)
                dst.update(from: src, count: tr.width)
            }
            if let t = make(key, p, width: w, height: h) { out[key] = t }
        }
        return out
    }

    /// タイルごとに画素を作る（並列）。fill は 0 で埋めたタイルに書く
    static func build(width w: Int, height h: Int, keys: [TileKey],
                      _ fill: (TileKey, UnsafeMutablePointer<UInt8>) -> Void) -> [TileKey: MaskTile] {
        var made = [MaskTile?](repeating: nil, count: keys.count)
        made.withUnsafeMutableBufferPointer { m in
            let base = UInt(bitPattern: m.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: keys.count) { i in
                let p = blankTile()
                fill(keys[i], p)
                let slot = UnsafeMutablePointer<MaskTile?>(bitPattern: base)! + i
                slot.pointee = make(keys[i], p, width: w, height: h)
            }
        }
        var out: [TileKey: MaskTile] = [:]
        for (i, t) in made.enumerated() where t != nil { out[keys[i]] = t }
        return out
    }

    // MARK: 生成

    public static func fromPath(_ path: CGPath, width: Int, height: Int, antialias: Bool = true) -> SelectionMask {
        // パスの周りだけを、タイル 1 段ずつの帯にして描く（原稿全体の配列を作らない）
        let box = IntRect.enclosing(path.boundingBoxOfPath).insetBy(-1).intersection(IntRect(x: 0, y: 0, width: width, height: height))
        var tiles: [TileKey: MaskTile] = [:]
        guard !box.isEmpty else { return SelectionMask(width: width, height: height, tiles: tiles) }
        var band = [UInt8](repeating: 0, count: box.width * kTileSize)
        for ty in (box.minY / kTileSize)...((box.maxY - 1) / kTileSize) {
            let r = IntRect(minX: box.minX, minY: max(box.minY, ty * kTileSize), maxX: box.maxX, maxY: min(box.maxY, (ty + 1) * kTileSize))
            band.withUnsafeMutableBytes { ptr in
                ptr.initializeMemory(as: UInt8.self, repeating: 0)
                guard let ctx = CGContext(data: ptr.baseAddress, width: r.width, height: r.height, bitsPerComponent: 8,
                                          bytesPerRow: r.width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                // 原稿の (x, y) を、帯の (x - minX, y - minY) に（上が 0 行目）
                ctx.translateBy(x: CGFloat(-r.minX), y: CGFloat(r.height + r.minY))
                ctx.scaleBy(x: 1, y: -1)
                ctx.setShouldAntialias(antialias)
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.addPath(path)
                ctx.fillPath()
            }
            band.withUnsafeBufferPointer { p in
                tiles.merge(Self.tiles(width: width, height: height, region: r, source: p.baseAddress!, rowBytes: r.width)) { a, _ in a }
            }
        }
        return SelectionMask(width: width, height: height, tiles: tiles)
    }

    public static func all(width: Int, height: Int) -> SelectionMask {
        let canvas = IntRect(x: 0, y: 0, width: width, height: height)
        let tiles = build(width: width, height: height, keys: canvas.tileKeys) { key, p in
            let r = key.rect.intersection(canvas)
            for y in r.minY..<r.maxY {
                (p + (y - key.y * kTileSize) * kTileSize).update(repeating: 255, count: r.width)
            }
        }
        return SelectionMask(width: width, height: height, tiles: tiles)
    }

    // MARK: 演算

    /// 既存の選択（nil = 全体非選択）と新しいマスクを合成する
    public static func combine(_ current: SelectionMask?, _ new: SelectionMask, op: SelectionOp) -> SelectionMask? {
        let result: SelectionMask
        switch op {
        case .replace:
            result = new
        case .add:
            guard let cur = current else { return new.isEmpty ? nil : new }
            result = merge(cur, new, keys: Set(cur.tiles.keys).union(new.tiles.keys)) { a, b in
                // 片方が持っていなければもう片方をそのまま使い、全部 255 ならそれを使う
                if a == nil || b === MaskTile.full { return .share(b) }
                if b == nil || a === MaskTile.full { return .share(a) }
                return .compute { max($0, $1) }
            }
        case .subtract:
            guard let cur = current else { return nil }
            result = merge(cur, new, keys: Array(cur.tiles.keys)) { a, b in
                if b == nil { return .share(a) }
                if b === MaskTile.full { return .share(nil) }
                return .compute { UInt8((Int($0) * (255 - Int($1)) + 127) / 255) }
            }
        case .intersect:
            guard let cur = current else { return nil }
            result = merge(cur, new, keys: Array(Set(cur.tiles.keys).intersection(new.tiles.keys))) { a, b in
                if a === MaskTile.full { return .share(b) }
                if b === MaskTile.full { return .share(a) }
                return .compute { min($0, $1) }
            }
        }
        return result.isEmpty ? nil : result
    }

    private enum MergeStep {
        case share(MaskTile?)
        case compute((UInt8, UInt8) -> UInt8)
    }

    private static func merge<S: Sequence>(_ a: SelectionMask, _ b: SelectionMask, keys: S,
                                           _ step: (MaskTile?, MaskTile?) -> MergeStep) -> SelectionMask where S.Element == TileKey {
        var out: [TileKey: MaskTile] = [:]
        for key in keys {
            switch step(a.tiles[key], b.tiles[key]) {
            case .share(let t):
                if let t { out[key] = t }
            case .compute(let f):
                let pa = a.tilePointer(key), pb = b.tilePointer(key)
                let p = blankTile()
                let r = key.rect.intersection(IntRect(x: 0, y: 0, width: a.width, height: a.height))
                for y in 0..<r.height {
                    for x in 0..<r.width {
                        let i = y * kTileSize + x
                        p[i] = f(pa?[i] ?? 255, pb?[i] ?? 255)
                    }
                }
                if let t = make(key, p, width: a.width, height: a.height) { out[key] = t }
            }
        }
        return SelectionMask(width: a.width, height: a.height, tiles: out)
    }

    public func inverted() -> SelectionMask? {
        let canvas = IntRect(x: 0, y: 0, width: width, height: height)
        var keep: [TileKey: MaskTile] = [:]
        var compute: [TileKey] = []
        for key in canvas.tileKeys {
            let t = tiles[key]
            if t === MaskTile.full { continue }
            if t == nil && Self.isInterior(key, width, height) { keep[key] = .full; continue }
            compute.append(key)
        }
        let made = Self.build(width: width, height: height, keys: compute) { key, p in
            let src = tilePointer(key)
            let r = key.rect.intersection(canvas)
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let i = y * kTileSize + x
                    p[i] = 255 - (src?[i] ?? 255)
                }
            }
        }
        let r = SelectionMask(width: width, height: height, tiles: keep.merging(made) { a, _ in a })
        return r.isEmpty ? nil : r
    }

    /// アフィン変換したマスク（バイリニア）
    public func transformed(_ t: CGAffineTransform) -> SelectionMask? {
        let inv = t.inverted()
        let canvas = IntRect(x: 0, y: 0, width: width, height: height)
        let dstBounds = IntRect.enclosing(bounds.cgRect.applying(t)).intersection(canvas)
        let made = Self.build(width: width, height: height, keys: dstBounds.tileKeys) { key, p in
            let tr = key.rect.intersection(dstBounds)
            // このタイルが読む元の範囲を、タイルから集めて 1 枚の配列にする（原稿の外は 0）
            let srcRect = IntRect.enclosing(tr.cgRect.applying(inv))
            let win = srcRect.isEmpty || srcRect.area > canvas.insetBy(-2).area
                ? canvas.insetBy(-2) : srcRect.insetBy(-2).intersection(canvas.insetBy(-2))
            var buf = [UInt8](repeating: 0, count: max(win.area, 1))
            if !win.isEmpty {
                copy(win.intersection(canvas), into: &buf, window: win)
            }
            buf.withUnsafeBufferPointer { b in
                let wp = b.baseAddress!
                for y in tr.minY..<tr.maxY {
                    for x in tr.minX..<tr.maxX {
                        let q = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(inv)
                        let v = bilinear8(wp, window: win, canvasW: width, canvasH: height, Float(q.x) - 0.5, Float(q.y) - 0.5)
                        p[(y - key.y * kTileSize) * kTileSize + x - key.x * kTileSize] = UInt8(min(255, v + 0.5))
                    }
                }
            }
        }
        let r = SelectionMask(width: width, height: height, tiles: made)
        return r.isEmpty ? nil : r
    }

    /// rect（原稿の内側）の値を、window を覆う配列に写す
    func copy(_ rect: IntRect, into buf: inout [UInt8], window win: IntRect) {
        buf.withUnsafeMutableBufferPointer { b in
            for key in rect.tileKeys {
                let sp = tilePointer(key)
                let r = key.rect.intersection(rect)
                for y in r.minY..<r.maxY {
                    let dst = b.baseAddress! + (y - win.minY) * win.width + (r.minX - win.minX)
                    if let sp {
                        dst.update(from: sp + (y - key.y * kTileSize) * kTileSize + (r.minX - key.x * kTileSize), count: r.width)
                    } else {
                        dst.update(repeating: 255, count: r.width)
                    }
                }
            }
        }
    }

    // MARK: 輪郭（選択範囲の点線表示用）

    public var outline: CGPath {
        if let c = cachedOutline { return c }
        let path = CGMutablePath()
        let b = bounds
        if !b.isEmpty {
            // 1 行ずつ「内側か」を並べ、上の行・左の画素と違う所が縁
            let x0 = b.minX - 1, n = b.width + 2
            let canvas = IntRect(x: 0, y: 0, width: width, height: height)
            var prev = [Bool](repeating: false, count: n)
            var cur = [Bool](repeating: false, count: n)
            var rowBuf = [UInt8](repeating: 0, count: n)
            var vStart = [Int](repeating: -1, count: n)
            func load(_ y: Int) {
                for i in 0..<n { rowBuf[i] = 0 }
                let r = IntRect(x: x0, y: y, width: n, height: 1).intersection(canvas)
                if !r.isEmpty { copy(r, into: &rowBuf, window: IntRect(x: x0, y: y, width: n, height: 1)) }
                for i in 0..<n { cur[i] = rowBuf[i] >= 128 }
            }
            for y in b.minY...b.maxY {
                if y < b.maxY { load(y) } else { for i in 0..<n { cur[i] = false } }
                // 水平の縁（y の行と y - 1 の行の境）
                var runStart = -1
                for x in b.minX...b.maxX {
                    let i = x - x0
                    let edge = x < b.maxX && prev[i] != cur[i]
                    if edge {
                        if runStart < 0 { runStart = x }
                    } else if runStart >= 0 {
                        path.move(to: CGPoint(x: runStart, y: y))
                        path.addLine(to: CGPoint(x: x, y: y))
                        runStart = -1
                    }
                }
                // 垂直の縁（x - 1 と x の境）。列ごとに続きをためて、途切れたら描く
                for x in b.minX...b.maxX {
                    let i = x - x0
                    let edge = y < b.maxY && cur[i - 1] != cur[i]
                    if edge {
                        if vStart[i] < 0 { vStart[i] = y }
                    } else if vStart[i] >= 0 {
                        path.move(to: CGPoint(x: x, y: vStart[i]))
                        path.addLine(to: CGPoint(x: x, y: y))
                        vStart[i] = -1
                    }
                }
                swap(&prev, &cur)
            }
        }
        cachedOutline = path
        return path
    }
}

@inline(__always) func bilinear8(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ fx: Float, _ fy: Float) -> Float {
    bilinear8(p, window: IntRect(x: 0, y: 0, width: w, height: h), canvasW: w, canvasH: h, fx, fy)
}

/// 原稿の座標 (fx, fy) を、window を覆う配列から読む（原稿の外は 0）
@inline(__always) func bilinear8(_ p: UnsafePointer<UInt8>, window win: IntRect, canvasW w: Int, canvasH h: Int,
                                 _ fx: Float, _ fy: Float) -> Float {
    // 範囲外（NaN を含む）は 0。Float→Int 変換のトラップを避ける
    guard fx > -2, fy > -2, fx < Float(w) + 1, fy < Float(h) + 1 else { return 0 }
    let x0 = Int(floor(fx)), y0 = Int(floor(fy))
    let tx = fx - Float(x0), ty = fy - Float(y0)
    @inline(__always) func at(_ x: Int, _ y: Int) -> Float {
        (x >= 0 && y >= 0 && x < w && y < h && win.contains(x, y)) ? Float(p[(y - win.minY) * win.width + (x - win.minX)]) : 0
    }
    let a = at(x0, y0) + (at(x0 + 1, y0) - at(x0, y0)) * tx
    let b = at(x0, y0 + 1) + (at(x0 + 1, y0 + 1) - at(x0, y0 + 1)) * tx
    return a + (b - a) * ty
}
