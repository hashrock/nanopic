import CoreGraphics
import CoreText
import Foundation

/// 文字ツールの設定（書類によらない道具の状態）
public struct TextSettings: Codable, Equatable, Sendable {
    /// フォントのファミリー名。空ならシステムのフォント
    public var fontFamily: String = ""
    /// 文字の大きさ（キャンバスの px）
    public var size: Double = 48
    public var antialias = true
    /// 縦書き（列は右から左へ並ぶ）
    public var vertical = false
    /// 字間（1/1000 em。Photoshop のトラッキングと同じ単位）。0 でフォントのまま
    public var tracking: Double = 0
    /// 行間（フォントの行の高さに対する倍率）。1 でフォントのまま。縦書きでは列の間
    public var lineSpacing: Double = 1

    public static let sizeRange: ClosedRange<Double> = 4...1000
    public static let trackingRange: ClosedRange<Double> = -300...1000
    public static let lineSpacingRange: ClosedRange<Double> = 0.5...3

    public init(fontFamily: String = "", size: Double = 48, antialias: Bool = true, vertical: Bool = false,
                tracking: Double = 0, lineSpacing: Double = 1) {
        self.fontFamily = fontFamily
        self.size = size
        self.antialias = antialias
        self.vertical = vertical
        self.tracking = tracking
        self.lineSpacing = lineSpacing
    }

    /// 字間（キャンバスの px。CoreText の kern に渡す）
    public var kern: CGFloat { CGFloat(tracking / 1000 * size) }

    /// 行送り（キャンバスの px）。フォントの行の高さ × 倍率
    public func linePitch(_ font: CTFont) -> CGFloat {
        TextRasterizer.lineHeight(font) * CGFloat(min(max(lineSpacing, Self.lineSpacingRange.lowerBound), Self.lineSpacingRange.upperBound))
    }

    private enum CodingKeys: String, CodingKey { case fontFamily, size, antialias, vertical, tracking, lineSpacing }

    /// 前の版で保存した設定（vertical がない）も読めるよう、ない項目は既定値にする
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? ""
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? 48
        antialias = try c.decodeIfPresent(Bool.self, forKey: .antialias) ?? true
        vertical = try c.decodeIfPresent(Bool.self, forKey: .vertical) ?? false
        tracking = try c.decodeIfPresent(Double.self, forKey: .tracking) ?? 0
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? 1
    }

    /// 使うフォント。ファミリー名が見つからなければシステムのフォント
    public var font: CTFont {
        let size = CGFloat(min(max(self.size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound))
        if !fontFamily.isEmpty {
            let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: fontFamily] as CFDictionary)
            let f = CTFontCreateWithFontDescriptor(desc, size, nil)
            if (CTFontCopyFamilyName(f) as String) == fontFamily { return f }
        }
        return CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    /// 選べるフォントのファミリー名（名前順）
    public static func availableFamilies() -> [String] {
        let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        // 「.」で始まるのはシステム内部のフォント
        return names.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// 文字レイヤーの中身（docs/text-layers.md）。画素はいつもこれから作り直すキャッシュで、ブラシなどで画素に手を入れると
/// ただの画素のレイヤーに戻る（ラスタライズ）。PSD には画素と一緒に、Nanopic 独自のブロック（nTxt）として書く
public struct TextContent: Codable, Equatable, Sendable {
    public var string: String
    /// フォントのファミリー名。空ならシステムのフォント
    public var fontFamily: String
    /// 文字の大きさ（キャンバスの px）
    public var size: Double
    public var antialias: Bool
    /// 文字の色（sRGB、0...1）
    public var color: SIMD3<Float>
    /// 基準点（キャンバス座標）。横書きは 1 行目の左上、縦書きは 1 列目の右上
    public var x: Double
    public var y: Double
    public var vertical: Bool
    /// 字間（1/1000 em）
    public var tracking: Double
    /// 行間（フォントの行の高さに対する倍率）
    public var lineSpacing: Double

    public init(string: String, settings: TextSettings, color: SIMD3<Float>, origin: CGPoint) {
        self.string = string
        fontFamily = settings.fontFamily
        size = settings.size
        antialias = settings.antialias
        vertical = settings.vertical
        tracking = settings.tracking
        lineSpacing = settings.lineSpacing
        self.color = color
        x = origin.x
        y = origin.y
    }

    private enum CodingKeys: String, CodingKey { case string, fontFamily, size, antialias, color, x, y, vertical, tracking, lineSpacing }

    /// 前の版で書いた nTxt（字間・行間がない）も読めるよう、ない項目は既定値にする
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        string = try c.decode(String.self, forKey: .string)
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? ""
        size = try c.decode(Double.self, forKey: .size)
        antialias = try c.decodeIfPresent(Bool.self, forKey: .antialias) ?? true
        color = try c.decode(SIMD3<Float>.self, forKey: .color)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        vertical = try c.decodeIfPresent(Bool.self, forKey: .vertical) ?? false
        tracking = try c.decodeIfPresent(Double.self, forKey: .tracking) ?? 0
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? 1
    }

    public var settings: TextSettings {
        get { TextSettings(fontFamily: fontFamily, size: size, antialias: antialias, vertical: vertical, tracking: tracking, lineSpacing: lineSpacing) }
        set {
            fontFamily = newValue.fontFamily
            size = newValue.size
            antialias = newValue.antialias
            vertical = newValue.vertical
            tracking = newValue.tracking
            lineSpacing = newValue.lineSpacing
        }
    }

    public var origin: CGPoint {
        get { CGPoint(x: x, y: y) }
        set { x = newValue.x; y = newValue.y }
    }

    /// 実際に使うフォントの PostScript 名（PSD の文字の情報に書く）
    public var postScriptName: String { CTFontCopyPostScriptName(settings.font) as String }

    /// レイヤーの名前（Photoshop と同じく、文字の頭）
    public var layerName: String {
        let line = string.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? L("文字") : String(t.prefix(24))
    }
}

/// 文字列を、塗る量（0...255）のマスクにする
public enum TextRasterizer {
    /// 文字レイヤーの中身のマスク（縦書きにも対応）
    public static func mask(_ content: TextContent) -> (mask: [UInt8], bounds: IntRect) {
        content.vertical
            ? verticalMask(content.string, settings: content.settings, topRight: content.origin)
            : mask(content.string, settings: content.settings, origin: content.origin)
    }

    /// 縦書きのマスク。topRight は 1 列目の右上（キャンバス座標）。改行で次の列（左）に移る。
    /// 和文は立て、欧文は横に寝かせる（CoreText の縦書きの組版に任せる）
    public static func verticalMask(_ text: String, settings: TextSettings, topRight: CGPoint) -> (mask: [UInt8], bounds: IntRect) {
        let font = verticalFont(settings.font)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let horizontalAttrs = [kCTFontAttributeName: font, kCTKernAttributeName: settings.kern] as CFDictionary
        var longest: CGFloat = 0
        for l in lines {
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, String(l) as CFString, horizontalAttrs)!)
            longest = max(longest, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        guard longest > 0 else { return ([], .zero) }
        let em = CTFontGetSize(font)
        let pitch = settings.linePitch(font)
        let pad = ceil(em * 0.5) + 2
        // 行間: 列と列の間を、フォントの行の高さからの差だけ足し引きする
        var spacing = pitch - lineHeight(font)
        let paragraph = withUnsafeBytes(of: &spacing) { p in
            var setting = CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: p.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attrs = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true,
                     kCTVerticalFormsAttributeName: true, kCTKernAttributeName: settings.kern,
                     kCTParagraphStyleAttributeName: paragraph] as CFDictionary
        let attributed = CFAttributedStringCreate(nil, normalized as CFString, attrs)!
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let total = CFAttributedStringGetLength(attributed)
        // 枠が足りないと、CoreText は折り返したり、はみ出た列を描かなかったりする（フォントによって列の間隔が
        // 行の高さより広い。システムのフォントの和文など）。全部が入るまで枠を広げて組み直す
        var colHeight = ceil(longest * 1.25 + em * 2)
        var areaWidth = ceil(max(pitch, lineHeight(font)) * CGFloat(lines.count) * 1.5 + em * 2)
        var frame: CTFrame
        var tries = 0
        while true {
            frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                             CGPath(rect: CGRect(x: 0, y: 0, width: areaWidth, height: colHeight), transform: nil),
                                             [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary)
            let visible = CTFrameGetVisibleStringRange(frame)
            let columns = (CTFrameGetLines(frame) as? [CTLine])?.count ?? 0
            if (visible.location + visible.length >= total && columns <= lines.count) || tries >= 6 { break }
            if columns > lines.count { colHeight *= 1.6 } else { areaWidth *= 2 }
            tries += 1
        }
        let left = topRight.x - areaWidth
        let bx = Int(floor(left)) - Int(pad), by = Int(floor(topRight.y)) - Int(pad)
        let fx = left - floor(left), fy = topRight.y - floor(topRight.y)
        let w = Int(areaWidth + fx) + Int(pad) * 2 + 1
        let h = Int(colHeight + fy) + Int(pad) * 2 + 1
        // CG の座標は上向き。枠の上端を基準点の高さに、右端を基準点の x に合わせる
        let rect = CGRect(x: pad + fx, y: CGFloat(h) - pad - fy - colHeight, width: areaWidth, height: colHeight)
        frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil),
                                         [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary)
        var data = [UInt8](repeating: 0, count: w * h)
        data.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setShouldAntialias(settings.antialias)
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.textMatrix = .identity
            CTFrameDraw(frame, ctx)
        }
        return crop(data, w: w, h: h, originX: bx, originY: by)
    }

    /// 何も描かれていない縁を削り、キャンバス座標の範囲を付けて返す（originX/Y はバッファの左上のキャンバス座標）
    static func crop(_ data: [UInt8], w: Int, h: Int, originX: Int, originY: Int) -> (mask: [UInt8], bounds: IntRect) {
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where data[y * w + x] != 0 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return ([], .zero) }
        let cw = maxX - minX + 1, ch = maxY - minY + 1
        var cropped = [UInt8](repeating: 0, count: cw * ch)
        for y in 0..<ch {
            for x in 0..<cw { cropped[y * cw + x] = data[(y + minY) * w + x + minX] }
        }
        return (cropped, IntRect(x: originX + minX, y: originY + minY, width: cw, height: ch))
    }

    /// 縦書きに使うフォント。システムのフォント（内部の名前が `.` で始まる）には縦書きの寸法がなく、改行の文字の列が
    /// 3.5 em ほどに広がるので、和文の代わりに使われているヒラギノ角ゴ W3 で組む（PSD に書く名前と同じ）
    static func verticalFont(_ font: CTFont) -> CTFont {
        guard (CTFontCopyPostScriptName(font) as String).hasPrefix(".") else { return font }
        return CTFontCreateWithName("HiraginoSans-W3" as CFString, CTFontGetSize(font), nil)
    }

    /// 1 行の高さ（キャンバスの px）
    public static func lineHeight(_ font: CTFont) -> CGFloat {
        ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
    }

    /// 文字列のマスク。origin は 1 行目の左上（キャンバス座標。y は下向き）。改行で複数行にできる。
    /// 返す mask は bounds の大きさ（行ごと、上から）で、bounds はキャンバスの外にはみ出すことがある
    public static func mask(_ text: String, settings: TextSettings, origin: CGPoint) -> (mask: [UInt8], bounds: IntRect) {
        let font = settings.font
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        // 色は描くときのコンテキストの塗りの色（白）を使う
        let attrs = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true,
                     kCTKernAttributeName: settings.kern] as CFDictionary
        let ctLines = lines.map { CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, String($0) as CFString, attrs)!) }
        let lh = settings.linePitch(font)
        let ascent = CTFontGetAscent(font)
        // 字形は送り幅や行の高さからはみ出すことがある（斜体・装飾など）ので余白をとる
        let pad = ceil(CTFontGetSize(font) * 0.5) + 2
        var width: CGFloat = 0
        for l in ctLines { width = max(width, CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))) }
        guard width > 0 else { return ([], .zero) }
        let ox = Int(floor(origin.x)), oy = Int(floor(origin.y))
        let fx = origin.x - CGFloat(ox), fy = origin.y - CGFloat(oy)
        let w = Int(ceil(width + fx)) + Int(pad) * 2
        let h = Int(ceil(lh * CGFloat(ctLines.count) + fy)) + Int(pad) * 2
        var data = [UInt8](repeating: 0, count: w * h)
        data.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setShouldAntialias(settings.antialias)
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.textMatrix = .identity
            // CG の座標は上向き。メモリの 1 行目が画像の上端
            for (i, l) in ctLines.enumerated() {
                let baseline = CGFloat(h) - (pad + fy + ascent + lh * CGFloat(i))
                ctx.textPosition = CGPoint(x: pad + fx, y: baseline)
                CTLineDraw(l, ctx)
            }
        }
        return crop(data, w: w, h: h, originX: ox - Int(pad), originY: oy - Int(pad))
    }
}

extension Editor {
    /// 文字を描画色で編集レイヤーに描く（取り消しは 1 回分）。選択範囲があればその中だけ。
    /// origin は 1 行目の左上（キャンバス座標）。描いたら true
    @discardableResult
    public func drawText(_ text: String, at origin: CGPoint, settings: TextSettings? = nil, color: SIMD3<Float>? = nil) -> Bool {
        commitTransform()
        guard canPaintOnActiveLayer, let layer = doc.activeLayer,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let (mask, bounds) = TextRasterizer.mask(text, settings: settings ?? textSettings, origin: origin)
        guard !bounds.isEmpty, !bounds.intersection(doc.bounds).isEmpty else { return false }
        let w = bounds.width
        paintMasks([MaskPaint(bounds: bounds, color: color ?? mainColor) { x, y in
            mask[(y - bounds.minY) * w + (x - bounds.minX)]
        }], layerID: layer.id, label: L("文字入れ"))
        return true
    }
}
