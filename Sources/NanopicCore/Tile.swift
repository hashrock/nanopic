import Foundation

/// 128x128 のピクセルタイル。中身は RGBA8 (premultiplied)。
/// `gen` は作成された編集世代。Undo スナップショット取得時に世代が進むため、
/// 古い世代のタイルは不変として扱い、書き込み時に複製する（Copy-on-Write）。
///
/// 描き終わったタイルは、中身に合わせて詰めて持つ（`packed()`。600dpi の原稿でメモリが足りるように）:
/// - `.ink`: 黒の濃淡だけ（RGB がすべて 0）。1 画素 1 バイト（不透明度）
/// - `.gray`: 白黒の濃淡だけ（R = G = B）。1 画素 2 バイト（premultiplied の明るさ・不透明度）
/// - `.solid`: 全部の画素が同じ色。4 バイト
/// 書き込みはいつも `.rgba` のタイルにする（`TileMap.mutableTile` が広げる）。読むときは `rgba(_:)`・`pixel(_:)`
public final class Tile: @unchecked Sendable {
    public enum Format: UInt8, Sendable {
        case rgba, gray, ink, solid
    }

    public let format: Format
    private let bytes: UnsafeMutablePointer<UInt8>
    public let gen: Int

    public init(gen: Int) {
        format = .rgba
        bytes = .allocate(capacity: kTilePixelCount * 4)
        bytes.initialize(repeating: 0, count: kTilePixelCount * 4)
        self.gen = gen
    }

    /// 複製（書き込み用。詰めたタイルは RGBA に広げる）
    public init(copying other: Tile, gen: Int) {
        format = .rgba
        bytes = .allocate(capacity: kTilePixelCount * 4)
        other.expand(into: bytes)
        self.gen = gen
    }

    /// 全部の画素が同じ色のタイル
    public convenience init(solid rgba: (UInt8, UInt8, UInt8, UInt8), gen: Int) {
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
        p[0] = rgba.0; p[1] = rgba.1; p[2] = rgba.2; p[3] = rgba.3
        self.init(format: .solid, bytes: p, gen: gen)
    }

    private init(format: Format, bytes: UnsafeMutablePointer<UInt8>, gen: Int) {
        self.format = format
        self.bytes = bytes
        self.gen = gen
    }

    deinit {
        bytes.deallocate()
    }

    /// 書き込み用の RGBA。`.rgba` のタイル（mutableTile・新しく作ったタイル）だけ
    public var pixels: UnsafeMutablePointer<UInt8> {
        precondition(format == .rgba, "詰めたタイルには書き込めない（mutableTile で広げる）") // l10n:skip
        return bytes
    }

    /// 画素の持ち分のバイト数
    public var byteCount: Int {
        switch format {
        case .rgba: return kTilePixelCount * 4
        case .gray: return kTilePixelCount * 2
        case .ink: return kTilePixelCount
        case .solid: return 4
        }
    }

    /// RGBA で読む。`.rgba` ならそのまま、詰めたタイルは scratch（kTilePixelCount * 4）に広げてそれを返す
    public func rgba(_ scratch: UnsafeMutablePointer<UInt8>) -> UnsafePointer<UInt8> {
        if format == .rgba { return UnsafePointer(bytes) }
        expand(into: scratch)
        return UnsafePointer(scratch)
    }

    /// RGBA で読む（詰めたタイルは一時的に広げる）
    public func withRGBA<R>(_ body: (UnsafePointer<UInt8>) throws -> R) rethrows -> R {
        if format == .rgba { return try body(UnsafePointer(bytes)) }
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 4)
        defer { scratch.deallocate() }
        expand(into: scratch)
        return try body(UnsafePointer(scratch))
    }

    /// RGBA に広げて out（kTilePixelCount * 4）に書く
    public func expand(into out: UnsafeMutablePointer<UInt8>) {
        switch format {
        case .rgba:
            out.update(from: bytes, count: kTilePixelCount * 4)
        case .gray:
            for i in 0..<kTilePixelCount {
                let v = bytes[i * 2], a = bytes[i * 2 + 1]
                out[i * 4] = v; out[i * 4 + 1] = v; out[i * 4 + 2] = v; out[i * 4 + 3] = a
            }
        case .ink:
            for i in 0..<kTilePixelCount {
                out[i * 4] = 0; out[i * 4 + 1] = 0; out[i * 4 + 2] = 0; out[i * 4 + 3] = bytes[i]
            }
        case .solid:
            let v = UnsafeRawPointer(bytes).loadUnaligned(as: UInt32.self)
            UnsafeMutableRawPointer(out).bindMemory(to: UInt32.self, capacity: kTilePixelCount)
                .initialize(repeating: v, count: kTilePixelCount)
        }
    }

    /// i 番目の画素（RGBA）
    @inline(__always) public func pixel(_ i: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        switch format {
        case .rgba:
            let p = bytes + i * 4
            return (p[0], p[1], p[2], p[3])
        case .gray:
            let v = bytes[i * 2]
            return (v, v, v, bytes[i * 2 + 1])
        case .ink:
            return (0, 0, 0, bytes[i])
        case .solid:
            return (bytes[0], bytes[1], bytes[2], bytes[3])
        }
    }

    /// i 番目の画素の不透明度
    @inline(__always) public func alpha(_ i: Int) -> UInt8 {
        switch format {
        case .rgba: return bytes[i * 4 + 3]
        case .gray: return bytes[i * 2 + 1]
        case .ink: return bytes[i]
        case .solid: return bytes[3]
        }
    }

    public var isTransparent: Bool {
        switch format {
        case .solid:
            return bytes[3] == 0
        case .ink:
            for i in 0..<kTilePixelCount where bytes[i] != 0 { return false }
            return true
        case .gray:
            for i in 0..<kTilePixelCount where bytes[i * 2 + 1] != 0 { return false }
            return true
        case .rgba:
            var i = 3
            let n = kTilePixelCount * 4
            while i < n {
                if bytes[i] != 0 { return false }
                i += 4
            }
            return true
        }
    }

    /// 中身に合わせて詰めたタイル（同じ世代）。詰められない・もう詰めてあるなら nil。中身は変わらない
    public func packed() -> Tile? {
        guard format != .solid else { return nil }
        if format == .rgba { return Self.pack(UnsafePointer(bytes), from: format, gen: gen) }
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 4)
        defer { scratch.deallocate() }
        expand(into: scratch)
        return Self.pack(UnsafePointer(scratch), from: format, gen: gen)
    }

    private static func pack(_ src: UnsafePointer<UInt8>, from current: Format, gen: Int) -> Tile? {
        let words = UnsafeRawPointer(src).bindMemory(to: UInt32.self, capacity: kTilePixelCount)
        let first = words[0]
        var same = true, ink = true, gray = true
        for i in 0..<kTilePixelCount {
            let w = words[i]
            if w != first { same = false }
            // リトルエンディアン: R が下位バイト
            let r = w & 0xFF, g = (w >> 8) & 0xFF, b = (w >> 16) & 0xFF
            if r | g | b != 0 { ink = false }
            if r != g || g != b { gray = false; if !same { break } }
        }
        if same {
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
            p.update(from: src, count: 4)
            return Tile(format: .solid, bytes: p, gen: gen)
        }
        if ink, current != .ink {
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount)
            for i in 0..<kTilePixelCount { p[i] = src[i * 4 + 3] }
            return Tile(format: .ink, bytes: p, gen: gen)
        }
        if gray, !ink, current == .rgba {
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 2)
            for i in 0..<kTilePixelCount { p[i * 2] = src[i * 4]; p[i * 2 + 1] = src[i * 4 + 3] }
            return Tile(format: .gray, bytes: p, gen: gen)
        }
        return nil
    }

    /// premultiplied の画素の明るさ（Rec.601 の重み。重みの和が 256 なので、不透明度を超えない）
    @inline(__always) static func luma(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt8 {
        UInt8((77 * Int(r) + 150 * Int(g) + 29 * Int(b) + 128) >> 8)
    }

    /// 白黒の濃淡に変えて詰めたタイル（グレーのレイヤー用）。どの形式からでも濃淡になる
    public func grayscaled() -> Tile {
        switch format {
        case .ink, .gray:
            return self
        case .solid:
            let p = pixel(0)
            if p.0 == p.1 && p.1 == p.2 { return self }
            let v = Self.luma(p.0, p.1, p.2)
            return Tile(solid: (v, v, v, p.3), gen: gen)
        case .rgba:
            break
        }
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 2)
        for i in 0..<kTilePixelCount {
            let q = bytes + i * 4
            p[i * 2] = Self.luma(q[0], q[1], q[2])
            p[i * 2 + 1] = q[3]
        }
        let t = Tile(format: .gray, bytes: p, gen: gen)
        return t.packed() ?? t
    }
}

public struct TileMap {
    public private(set) var tiles: [TileKey: Tile] = [:]

    public init() {}

    public subscript(key: TileKey) -> Tile? { tiles[key] }
    public var keys: Dictionary<TileKey, Tile>.Keys { tiles.keys }
    public var isEmpty: Bool { tiles.isEmpty }

    /// 書き込み可能なタイルを返す（必要なら複製・新規作成。詰めたタイルは RGBA に広げる）
    public mutating func mutableTile(_ key: TileKey, gen: Int) -> Tile {
        if let t = tiles[key] {
            if t.gen == gen && t.format == .rgba { return t }
            let c = Tile(copying: t, gen: gen)
            tiles[key] = c
            return c
        }
        let t = Tile(gen: gen)
        tiles[key] = t
        return t
    }

    public mutating func set(_ key: TileKey, _ tile: Tile?) {
        tiles[key] = tile
    }

    public mutating func removeAll() {
        tiles.removeAll()
    }

    public mutating func pruneTransparent(_ keys: [TileKey]) {
        for k in keys {
            if let t = tiles[k], t.isTransparent { tiles[k] = nil }
        }
    }

    /// 書き終えたタイルを詰める（透明なタイルは消す）。中身は変わらない
    public mutating func compact<S: Sequence>(_ keys: S) where S.Element == TileKey {
        for k in keys {
            guard let t = tiles[k], t.format == .rgba else { continue }
            if t.isTransparent { tiles[k] = nil } else if let p = t.packed() { tiles[k] = p }
        }
    }

    public mutating func compactAll() {
        compact(Array(tiles.keys))
    }

    /// 白黒の濃淡に変える（グレーのレイヤー）。詰めたタイル（1 色など）も変える
    public mutating func grayscale<S: Sequence>(_ keys: S) where S.Element == TileKey {
        for k in keys {
            guard let t = tiles[k] else { continue }
            tiles[k] = t.isTransparent ? nil : t.grayscaled()
        }
    }

    /// 色のある画素がない（グレーのレイヤーにしても見た目が変わらない）
    public var isGrayscale: Bool {
        tiles.values.allSatisfy { t in
            switch t.format {
            case .ink, .gray: return true
            case .solid:
                let p = t.pixel(0)
                return p.0 == p.1 && p.1 == p.2
            case .rgba:
                for i in 0..<kTilePixelCount {
                    let p = t.pixel(i)
                    if p.0 != p.1 || p.1 != p.2 { return false }
                }
                return true
            }
        }
    }

    /// 画素の持ち分のバイト数（詰めたタイルは小さい）
    public var byteCount: Int { tiles.values.reduce(0) { $0 + $1.byteCount } }

    public func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        guard x >= 0, y >= 0 else { return (0, 0, 0, 0) }
        let key = TileKey(x: x / kTileSize, y: y / kTileSize)
        guard let t = tiles[key] else { return (0, 0, 0, 0) }
        return t.pixel((y % kTileSize) * kTileSize + (x % kTileSize))
    }

    /// 不透明ピクセルのバウンディング矩形
    public func contentBounds() -> IntRect? {
        var result = IntRect.zero
        for (key, tile) in tiles {
            var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
            for y in 0..<kTileSize {
                let row = y * kTileSize
                for x in 0..<kTileSize where tile.alpha(row + x) != 0 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            if minX <= maxX {
                let r = IntRect(minX: key.x * kTileSize + minX, minY: key.y * kTileSize + minY,
                                maxX: key.x * kTileSize + maxX + 1, maxY: key.y * kTileSize + maxY + 1)
                result = result.union(r)
            }
        }
        return result.isEmpty ? nil : result
    }

    /// キャンバスサイズの RGBA8 premultiplied バッファへ展開
    public func toBuffer(width: Int, height: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        buf.withUnsafeMutableBufferPointer { p in
            copy(into: p.baseAddress!, width: width, height: height, rect: IntRect(x: 0, y: 0, width: width, height: height))
        }
        return buf
    }

    public func copy(into dst: UnsafeMutablePointer<UInt8>, width: Int, height: Int, rect: IntRect) {
        let r = rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: kTilePixelCount * 4)
        defer { scratch.deallocate() }
        for key in r.tileKeys {
            guard let t = tiles[key] else { continue }
            let px = t.rgba(scratch)
            let tr = key.rect.intersection(r)
            for y in tr.minY..<tr.maxY {
                let src = px + ((y - key.y * kTileSize) * kTileSize + (tr.minX - key.x * kTileSize)) * 4
                let d = dst + (y * width + tr.minX) * 4
                d.update(from: src, count: tr.width * 4)
            }
        }
    }

    /// キャンバスサイズのバッファからタイルマップを生成
    public static func from(buffer: UnsafePointer<UInt8>, width: Int, height: Int, gen: Int) -> TileMap {
        var map = TileMap()
        let full = IntRect(x: 0, y: 0, width: width, height: height)
        for key in full.tileKeys {
            let tr = key.rect.intersection(full)
            var any = false
            for y in tr.minY..<tr.maxY where !any {
                let row = buffer + (y * width) * 4
                for x in tr.minX..<tr.maxX where row[x * 4 + 3] != 0 {
                    any = true
                    break
                }
            }
            if !any { continue }
            let t = Tile(gen: gen)
            for y in tr.minY..<tr.maxY {
                let src = buffer + (y * width + tr.minX) * 4
                let d = t.pixels + ((y - key.y * kTileSize) * kTileSize + (tr.minX - key.x * kTileSize)) * 4
                d.update(from: src, count: tr.width * 4)
            }
            map.tiles[key] = t.packed() ?? t
        }
        return map
    }

    /// 単色で塗りつぶしたタイルマップ
    public static func filled(width: Int, height: Int, rgba: (UInt8, UInt8, UInt8, UInt8), gen: Int) -> TileMap {
        var map = TileMap()
        let full = IntRect(x: 0, y: 0, width: width, height: height)
        // 全部が中にあるタイルは 1 色のまま持つ。端のタイルだけ画素を埋める
        let solid = Tile(solid: rgba, gen: gen)
        for key in full.tileKeys {
            let tr = key.rect.intersection(full)
            if tr == key.rect {
                map.tiles[key] = solid
                continue
            }
            let t = Tile(gen: gen)
            for y in tr.minY..<tr.maxY {
                for x in tr.minX..<tr.maxX {
                    let o = ((y - key.y * kTileSize) * kTileSize + (x - key.x * kTileSize)) * 4
                    t.pixels[o] = rgba.0; t.pixels[o + 1] = rgba.1; t.pixels[o + 2] = rgba.2; t.pixels[o + 3] = rgba.3
                }
            }
            map.tiles[key] = t.packed() ?? t
        }
        return map
    }
}
