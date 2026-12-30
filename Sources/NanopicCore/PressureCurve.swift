import Foundation

/// ペンの筆圧カーブ: 横がペンから来た筆圧、縦が線に使う筆圧（どちらも 0...1）。
///
/// ペンの入力を StrokeInput にするときに通す（ブラシごとの筆圧の設定はそのあとに効く）。描いた線はあとからカーブを変えても変わらない。
/// マウスと指は筆圧が一定なので通さない。ペンや手の力は端末ごとに違うので、iCloud では同期しない
public struct PressureCurve: Equatable, Sendable {
    public struct Point: Equatable, Sendable, Codable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// 始め・中・終わりの 3 点。左から右へ、下がらない
    public let points: [Point]

    /// 点どうしの横の間隔の下限
    static let minGap = 0.05
    /// 触れている間の筆圧の下限。0 は「ペンが離れた」という意味になり、点が捨てられて線の形が変わるため
    static let minContact = 0.0001

    public static let soft = PressureCurve(unchecked: [(0, 0), (0.3, 0.6), (0.85, 1)])
    /// 少しやわらかく、いちばん弱い筆圧でも薄く見える（nanopaper の「標準」と同じ）
    public static let standard = PressureCurve(unchecked: [(0, 0.08), (0.45, 0.55), (1, 1)])
    /// 筆圧をそのまま使う（設定していないときはこれ）
    public static let linear = PressureCurve(unchecked: [(0, 0), (0.5, 0.5), (1, 1)])
    public static let hard = PressureCurve(unchecked: [(0.05, 0), (0.65, 0.35), (1, 1)])

    private init(unchecked p: [(Double, Double)]) {
        points = p.map { Point(x: $0.0, y: $0.1) }
    }

    /// 3 点が範囲の中にあり、左から右へ下がらずに並んでいるときだけ作れる
    public init?(points: [Point]) {
        guard points.count == 3, points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return nil }
        for (a, b) in zip(points, points.dropFirst()) {
            guard b.x - a.x >= Self.minGap - 1e-6, b.y >= a.y else { return nil }
        }
        self.points = points
    }

    /// i 番目の点を、隣の点を越えない範囲で (x, y) に近づけたもの
    public func moving(_ i: Int, toX x: Double, y: Double) -> PressureCurve {
        guard points.indices.contains(i) else { return self }
        let lo = i > 0 ? Point(x: points[i - 1].x + Self.minGap, y: points[i - 1].y) : Point(x: 0, y: 0)
        let hi = i < points.count - 1 ? Point(x: points[i + 1].x - Self.minGap, y: points[i + 1].y) : Point(x: 1, y: 1)
        var p = points
        p[i] = Point(x: min(max(x, lo.x), hi.x), y: min(max(y, lo.y), hi.y))
        return PressureCurve(points: p) ?? self
    }

    /// カーブの高さ。3 点を、途中で下がらない 3 次曲線（Fritsch–Carlson）で結ぶ。始めの点より左と終わりの点より右は平ら
    public func value(at p: Double) -> Double {
        let a = points[0], b = points[1], c = points[2]
        guard p > a.x else { return a.y }
        guard p < c.x else { return c.y }
        let h0 = b.x - a.x, h1 = c.x - b.x
        let d0 = (b.y - a.y) / h0, d1 = (c.y - b.y) / h1
        var mid = 0.0
        if d0 > 0 && d1 > 0 {
            let w0 = 2 * h1 + h0, w1 = h1 + 2 * h0
            mid = (w0 + w1) / (w0 / d0 + w1 / d1)
        }
        let first = min(max((3 * d0 - mid) / 2, 0), 3 * d0)
        let last = min(max((3 * d1 - mid) / 2, 0), 3 * d1)
        let (from, to, h, m0, m1) = p <= b.x ? (a, b, h0, first, mid) : (b, c, h1, mid, last)
        let t = (p - from.x) / h
        let t2 = t * t, t3 = t2 * t
        let start = (2 * t3 - 3 * t2 + 1) * from.y + (t3 - 2 * t2 + t) * h * m0
        let end = (3 * t2 - 2 * t3) * to.y + (t3 - t2) * h * m1
        return min(max(start + end, from.y), to.y)
    }

    /// ペンから来た筆圧を、線に使う筆圧にする
    public func apply(to pressure: Double) -> Double {
        // そのままのときは計算の誤差も入れない（設定していない人の線を変えない）
        guard self != .linear, pressure > 0 else { return pressure }
        return max(value(at: pressure), Self.minContact)
    }
}

extension PressureCurve: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        guard let curve = PressureCurve(points: try c.decode([Point].self)) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "invalid pressure curve")
        }
        self = curve
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(points)
    }
}

extension PressureCurve {
    static let defaultsKey = "pressureCurve.v1"

    /// 保存してあるカーブ。無いとき・壊れているときは筆圧をそのまま使う
    public static func load(from defaults: UserDefaults = .standard) -> PressureCurve {
        guard let d = defaults.data(forKey: defaultsKey) else { return .linear }
        return (try? JSONDecoder().decode(PressureCurve.self, from: d)) ?? .linear
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.defaultsKey) }
    }
}
