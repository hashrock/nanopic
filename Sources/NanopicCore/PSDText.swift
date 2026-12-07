import CoreText
import Foundation

/// Photoshop の文字の情報（追加レイヤー情報 TySh）を書く（docs/text-layers.md、docs/research/psd-text-layers.md）。
///
/// 箱（TySh の並びと記述子）は公開仕様どおり。中身の EngineData は公開されていないので、ag-psd が書くものと同じ形の
/// 固定のひな形に、文字列・フォント・大きさ・色・アンチエイリアスだけを差し込む。Photoshop は開くときに「更新」を求め、
/// 自分のエンジンで描き直す。画素（Nanopic で描いたもの）はいつも一緒に書くので、文字を描き直さないアプリでも見た目は正しい。
/// 縦書きはここでは書かない（Photoshop で確かめられるまで。ag-psd によると縦書きは Photoshop が落ちることがある）
enum PSDTypeTool {
    /// TySh の中身。dpi は書類の解像度（Photoshop の文字は 72 dpi の pt で持ち、変形の行列で画素に合わせる）
    static func tySh(_ t: TextContent, dpi: Double) -> [UInt8] {
        let font = t.settings.font
        let scale = dpi > 0 ? dpi / 72 : 1
        var w = Bytes()
        w.u16(1) // version
        // 変形: 72 dpi の pt から画素へ。平行移動は 1 行目のベースラインの左端
        for v in [scale, 0, 0, scale, t.x, t.y + Double(CTFontGetAscent(font))] { w.f64(v) }
        w.u16(50) // text version
        w.u32(16) // descriptor version
        w.descriptor(classID: "TxLr", [
            ("Txt ", .text(t.string.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r"))),
            ("textGridding", .enumerated(type: "textGridding", value: "None")),
            ("Ornt", .enumerated(type: "Ornt", value: "Hrzn")),
            ("AntA", .enumerated(type: "Annt", value: t.antialias ? "AnSm" : "Anno")),
            ("TextIndex", .long(0)),
            ("EngineData", .raw(engineData(t, pointSize: t.size / scale))),
        ])
        w.u16(1) // warp version
        w.u32(16)
        w.descriptor(classID: "warp", [
            ("warpStyle", .enumerated(type: "warpStyle", value: "warpNone")),
            ("warpValue", .double(0)),
            ("warpPerspective", .double(0)),
            ("warpPerspectiveOther", .double(0)),
            ("warpRotate", .enumerated(type: "Ornt", value: "Hrzn")),
            ("bounds", .object(classID: "Rctn", [
                ("Top ", .pixels(0)), ("Left", .pixels(0)), ("Btom", .pixels(0)), ("Rght", .pixels(0)),
            ])),
            ("uOrder", .long(0)),
            ("vOrder", .long(0)),
        ])
        // left, top, right, bottom（ag-psd と同じく 0）
        for _ in 0..<4 { w.u32(0) }
        return w.b
    }

    // MARK: - EngineData

    /// EngineData の値（PostScript 風の書式）
    indirect enum ED {
        case dict([(String, ED)])
        case array([ED])
        /// 数だけの配列。中身は書いたとおりの文字
        case numbers([String])
        case string(String)
        /// 数・真偽値など、書いたとおりの文字
        case literal(String)
    }

    /// ag-psd の数の書き方（小数 5 桁で、末尾の 0 と頭の 0 を落とす。1.0、.8、0.0）
    static func float(_ v: Double) -> String {
        var s = String(format: "%.5f", v.isFinite ? v : 0)
        s = s.replacingOccurrences(of: #"(\d)0+$"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^0+\.([1-9])"#, with: ".$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^-0+\.0(\d)"#, with: "-.0$1", options: .regularExpression)
        return s
    }

    static func engineData(_ t: TextContent, pointSize: Double) -> [UInt8] {
        // 文字列は段落の区切りが \r で、最後にも \r を置く
        var text = t.string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
        text += "\r"
        let length = String(text.utf16.count)
        let c = t.color
        let fill: ED = .dict([("Type", .literal("1")), ("Values", .numbers(["1.0", float(Double(c.x)), float(Double(c.y)), float(Double(c.z))]))])
        // システムのフォントは内部の名前（.SFNS… など）になり、ほかのアプリでは見つからない。代わりにヒラギノ角ゴを書く
        let fontName = t.postScriptName.hasPrefix(".") ? "HiraginoSans-W3" : t.postScriptName
        // 字間（Tracking は 1/1000 em）と行間（Leading は pt。自動の行送りをやめる）は、変えたときだけ書く
        var styleData: [(String, ED)] = [("Font", .literal("1")), ("FontSize", .literal(float(pointSize)))]
        if t.lineSpacing != 1 {
            let scale = pointSize > 0 ? t.size / pointSize : 1
            let leading = Double(t.settings.linePitch(t.settings.font)) / scale
            styleData += [("AutoLeading", .literal("false")), ("Leading", .literal(float(leading)))]
        }
        if t.tracking != 0 { styleData.append(("Tracking", .literal(String(Int(t.tracking.rounded()))))) }
        styleData += [("AutoKerning", .literal("true")), ("Kerning", .literal("0")), ("FillColor", fill)]
        let adjustments: ED = .dict([("Axis", .numbers(["1.0", "0.0", "1.0"])), ("XY", .numbers(["0.0", "0.0"]))])
        let paragraphProps: ED = .dict([
            ("Justification", .literal("0")), ("FirstLineIndent", .literal("0.0")), ("StartIndent", .literal("0.0")),
            ("EndIndent", .literal("0.0")), ("SpaceBefore", .literal("0.0")), ("SpaceAfter", .literal("0.0")),
            ("AutoHyphenate", .literal("true")), ("HyphenatedWordSize", .literal("6")), ("PreHyphen", .literal("2")),
            ("PostHyphen", .literal("2")), ("ConsecutiveHyphens", .literal("8")), ("Zone", .literal("36.0")),
            ("WordSpacing", .numbers([".8", "1.0", "1.33"])), ("LetterSpacing", .numbers(["0.0", "0.0", "0.0"])),
            ("GlyphSpacing", .numbers(["1.0", "1.0", "1.0"])), ("AutoLeading", .literal("1.2")), ("LeadingType", .literal("0")),
            ("Hanging", .literal("false")), ("Burasagari", .literal("false")), ("KinsokuOrder", .literal("0")),
            ("EveryLineComposer", .literal("false")),
        ])
        let black: ED = .dict([("Type", .literal("1")), ("Values", .numbers(["1.0", "0.0", "0.0", "0.0"]))])
        let normalStyle: ED = .dict([
            ("Font", .literal("1")), ("FontSize", .literal("12.0")), ("FauxBold", .literal("false")), ("FauxItalic", .literal("false")),
            ("AutoLeading", .literal("true")), ("Leading", .literal("0.0")), ("HorizontalScale", .literal("1.0")),
            ("VerticalScale", .literal("1.0")), ("Tracking", .literal("0")), ("AutoKerning", .literal("true")),
            ("Kerning", .literal("0")), ("BaselineShift", .literal("0.0")), ("FontCaps", .literal("0")),
            ("FontBaseline", .literal("0")), ("Underline", .literal("false")), ("Strikethrough", .literal("false")),
            ("Ligatures", .literal("true")), ("DLigatures", .literal("false")), ("BaselineDirection", .literal("2")),
            ("Tsume", .literal("0.0")), ("StyleRunAlignment", .literal("2")), ("Language", .literal("0")),
            ("NoBreak", .literal("false")), ("FillColor", black), ("StrokeColor", black), ("FillFlag", .literal("true")),
            ("StrokeFlag", .literal("false")), ("FillFirst", .literal("true")), ("YUnderline", .literal("1")),
            ("OutlineWidth", .literal("1.0")), ("CharacterDirection", .literal("0")), ("HindiNumbers", .literal("false")),
            ("Kashida", .literal("1")), ("DiacriticPos", .literal("2")),
        ])
        func kinsoku(_ name: String, noStart: String, noEnd: String) -> ED {
            .dict([("Name", .string(name)), ("NoStart", .string(noStart)), ("NoEnd", .string(noEnd)),
                   ("Keep", .string("―‥")), ("Hanging", .string("、。.,"))]) // l10n:skip 禁則の文字の組（Photoshop の既定）
        }
        let resources: ED = .dict([
            ("KinsokuSet", .array([
                kinsoku("PhotoshopKinsokuHard",
                        noStart: "、。，．・：；？！ー―’”）〕］｝〉》」』】ヽヾゝゞ々ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ゛゜?!)]},.:;℃℉¢％‰", // l10n:skip
                        noEnd: "‘“（〔［｛〈《「『【([{￥＄£＠§〒＃"), // l10n:skip
                kinsoku("PhotoshopKinsokuSoft",
                        noStart: "、。，．・：；？！’”）〕］｝〉》」』】ヽヾゝゞ々", // l10n:skip
                        noEnd: "‘“（〔［｛〈《「『【"), // l10n:skip
            ])),
            ("MojiKumiSet", .array((1...4).map { .dict([("InternalName", .string("Photoshop6MojiKumiSet\($0)"))]) })),
            ("TheNormalStyleSheet", .literal("0")),
            ("TheNormalParagraphSheet", .literal("0")),
            ("ParagraphSheetSet", .array([.dict([("Name", .string("Normal RGB")), ("DefaultStyleSheet", .literal("0")),
                                                 ("Properties", paragraphProps)])])),
            ("StyleSheetSet", .array([.dict([("Name", .string("Normal RGB")), ("StyleSheetData", normalStyle)])])),
            ("FontSet", .array([
                .dict([("Name", .string("AdobeInvisFont")), ("Script", .literal("0")), ("FontType", .literal("0")), ("Synthetic", .literal("0"))]),
                .dict([("Name", .string(fontName)), ("Script", .literal("0")), ("FontType", .literal("0")), ("Synthetic", .literal("0"))]),
            ])),
            ("SuperscriptSize", .literal(".583")),
            ("SuperscriptPosition", .literal(".333")),
            ("SubscriptSize", .literal(".583")),
            ("SubscriptPosition", .literal(".333")),
            ("SmallCapSize", .literal(".7")),
        ])
        let gridColor: ED = .dict([("Type", .literal("1")), ("Values", .numbers(["1.0", "0.0", "0.0", "1.0"]))])
        let root: ED = .dict([
            ("EngineDict", .dict([
                ("Editor", .dict([("Text", .string(text))])),
                ("ParagraphRun", .dict([
                    ("DefaultRunData", .dict([
                        ("ParagraphSheet", .dict([("DefaultStyleSheet", .literal("0")), ("Properties", .dict([]))])),
                        ("Adjustments", adjustments),
                    ])),
                    ("RunArray", .array([.dict([
                        ("ParagraphSheet", .dict([("DefaultStyleSheet", .literal("0")), ("Properties", paragraphProps)])),
                        ("Adjustments", adjustments),
                    ])])),
                    ("RunLengthArray", .numbers([length])),
                    ("IsJoinable", .literal("1")),
                ])),
                ("StyleRun", .dict([
                    ("DefaultRunData", .dict([("StyleSheet", .dict([("StyleSheetData", .dict([]))]))])),
                    ("RunArray", .array([.dict([("StyleSheet", .dict([("StyleSheetData", .dict(styleData))]))])])),
                    ("RunLengthArray", .numbers([length])),
                    ("IsJoinable", .literal("2")),
                ])),
                ("GridInfo", .dict([
                    ("GridIsOn", .literal("false")), ("ShowGrid", .literal("false")), ("GridSize", .literal("18.0")),
                    ("GridLeading", .literal("22.0")), ("GridColor", gridColor), ("GridLeadingFillColor", gridColor),
                    ("AlignLineHeightToGridFlags", .literal("false")),
                ])),
                ("AntiAlias", .literal(t.antialias ? "4" : "0")),
                ("UseFractionalGlyphWidths", .literal("true")),
                ("Rendered", .dict([
                    ("Version", .literal("1")),
                    ("Shapes", .dict([
                        ("WritingDirection", .literal("0")),
                        ("Children", .array([.dict([
                            ("ShapeType", .literal("0")),
                            ("Procession", .literal("0")),
                            ("Lines", .dict([("WritingDirection", .literal("0")), ("Children", .numbers([]))])),
                            ("Cookie", .dict([("Photoshop", .dict([
                                ("ShapeType", .literal("0")),
                                ("PointBase", .numbers(["0.0", "0.0"])),
                                ("Base", .dict([
                                    ("ShapeType", .literal("0")),
                                    ("TransformPoint0", .numbers(["1.0", "0.0"])),
                                    ("TransformPoint1", .numbers(["0.0", "1.0"])),
                                    ("TransformPoint2", .numbers(["0.0", "0.0"])),
                                ])),
                            ]))])),
                        ])])),
                    ])),
                ])),
            ])),
            ("ResourceDict", resources),
            ("DocumentResources", resources),
        ])
        var out: [UInt8] = Array("\n\n".utf8)
        serialize(root, indent: 0, inProperty: false, into: &out)
        return out
    }

    /// ag-psd の serializeEngineData と同じ書式（タブで字下げ）
    static func serialize(_ v: ED, indent: Int, inProperty: Bool, into out: inout [UInt8]) {
        func tabs(_ n: Int) { out.append(contentsOf: [UInt8](repeating: 9, count: n)) }
        func s(_ str: String) { out.append(contentsOf: Array(str.utf8)) }
        func prefix() { if inProperty { s(" ") } else { tabs(indent) } }
        switch v {
        case .literal(let l):
            prefix(); s(l)
        case .string(let str):
            prefix()
            s("(")
            out.append(0xFE); out.append(0xFF)
            for u in str.utf16 {
                for b in [UInt8(u >> 8), UInt8(u & 0xFF)] {
                    if b == 40 || b == 41 || b == 92 { out.append(92) }
                    out.append(b)
                }
            }
            s(")")
        case .numbers(let ns):
            prefix()
            s("[")
            for n in ns { s(" "); s(n) }
            s(" ]")
        case .array(let items):
            prefix()
            s("[\n")
            for item in items {
                serialize(item, indent: indent, inProperty: false, into: &out)
                s("\n")
            }
            tabs(indent); s("]")
        case .dict(let pairs):
            if inProperty { s("\n") }
            tabs(indent); s("<<\n")
            for (k, val) in pairs {
                tabs(indent + 1); s("/" + k)
                serialize(val, indent: indent + 1, inProperty: true, into: &out)
                s("\n")
            }
            tabs(indent); s(">>")
        }
    }

    // MARK: - 記述子

    enum Item {
        case text(String)
        case enumerated(type: String, value: String)
        case long(Int32)
        case double(Double)
        case pixels(Double)
        case raw([UInt8])
        case object(classID: String, [(String, Item)])
    }

    struct Bytes {
        var b: [UInt8] = []
        mutating func u16(_ v: UInt16) { b += [UInt8(v >> 8), UInt8(v & 0xFF)] }
        mutating func u32(_ v: UInt32) { b += [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        mutating func f64(_ v: Double) {
            let bits = v.bitPattern
            for k in (0..<8).reversed() { b.append(UInt8((bits >> UInt64(k * 8)) & 0xFF)) }
        }
        mutating func ascii(_ s: String) { b += Array(s.utf8) }

        /// 4 文字ならクラス ID（長さ 0）、ほかは長さつきの文字列
        mutating func key(_ k: String) {
            if k.utf8.count == 4 { u32(0) } else { u32(UInt32(k.utf8.count)) }
            ascii(k)
        }

        /// 長さ（終わりの 0 を含む）と UTF-16 と 0
        mutating func unicode(_ s: String) {
            let units = Array(s.utf16)
            u32(UInt32(units.count + 1))
            for u in units { u16(u) }
            u16(0)
        }

        mutating func descriptor(classID: String, _ items: [(String, Item)]) {
            unicode("")
            key(classID)
            u32(UInt32(items.count))
            for (k, item) in items {
                key(k)
                value(item)
            }
        }

        mutating func value(_ item: Item) {
            switch item {
            case .text(let s): ascii("TEXT"); unicode(s)
            case .enumerated(let type, let v): ascii("enum"); key(type); key(v)
            case .long(let v): ascii("long"); u32(UInt32(bitPattern: v))
            case .double(let v): ascii("doub"); f64(v)
            case .pixels(let v): ascii("UntF"); ascii("#Pxl"); f64(v)
            case .raw(let data): ascii("tdta"); u32(UInt32(data.count)); b += data
            case .object(let cls, let items): ascii("Objc"); descriptor(classID: cls, items)
            }
        }
    }
}
