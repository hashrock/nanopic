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

    public static let sizeRange: ClosedRange<Double> = 4...1000

    public init(fontFamily: String = "", size: Double = 48, antialias: Bool = true) {
        self.fontFamily = fontFamily
        self.size = size
        self.antialias = antialias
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

/// 文字列を、塗る量（0...255）のマスクにする
public enum TextRasterizer {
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
        let attrs = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as CFDictionary
        let ctLines = lines.map { CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, String($0) as CFString, attrs)!) }
        let lh = lineHeight(font)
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
        // 何も描かれていない縁を削る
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
        let bounds = IntRect(x: ox - Int(pad) + minX, y: oy - Int(pad) + minY, width: cw, height: ch)
        return (cropped, bounds)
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
