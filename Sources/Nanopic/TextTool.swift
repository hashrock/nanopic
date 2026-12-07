import AppKit
import NanopicCore
import SwiftUI

// MARK: - 文字ツールの設定

struct TextOptionsView: View {
    @Binding var settings: TextSettings
    var showsHelp = true

    private static let families = TextSettings.availableFamilies()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("フォント", selection: $settings.fontFamily) {
                Text("システム").tag("")
                Divider()
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
            }
            .font(.caption)
            .controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text("文字の大きさ").font(.caption)
                    Spacer()
                    TextField("", value: $settings.size, format: .number.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(width: 48)
                        .controlSize(.small)
                    Text("px").font(.caption).foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { log(min(max(settings.size, 4), 1000)) },
                                      set: { settings.size = exp($0).rounded() }),
                       in: log(4)...log(1000))
                    .controlSize(.small)
            }
            Toggle("アンチエイリアス", isOn: $settings.antialias).font(.caption)
            Toggle("縦書き", isOn: $settings.vertical).font(.caption)
            spacingSlider("字間", value: $settings.tracking, range: TextSettings.trackingRange, step: 10, format: "%.0f")
            spacingSlider("行間", value: Binding(get: { settings.lineSpacing * 100 }, set: { settings.lineSpacing = $0 / 100 }),
                          range: TextSettings.lineSpacingRange.lowerBound * 100...TextSettings.lineSpacingRange.upperBound * 100,
                          step: 5, format: "%.0f%%")
            if showsHelp {
                Text("クリックした所に文字レイヤーを作る。文字レイヤーをクリックすると直せる\nReturn で改行、⌘Return で確定、Esc で取り消し")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension TextOptionsView {
    /// 字間（1/1000 em）・行間（%）のスライダー。ダブルクリックで既定に戻す
    func spacingSlider(_ label: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(String(format: format, value.wrappedValue)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
        .help("字間は 1/1000 em（Photoshop のトラッキングと同じ）、行間はフォントの行の高さに対する割合")
    }
}

// MARK: - キャンバスの上の入力欄

/// 入力欄。⌘Return（またはテンキーの Enter）で確定する。Return は改行（変換中の Return は IME が受け取る）
final class TextEntryView: NSTextView {
    var onCommit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, !hasMarkedText(), event.keyCode == 76 || event.modifierFlags.contains(.command) {
            onCommit?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘Return はメニューより先に受け取る
        if event.keyCode == 36, event.modifierFlags.contains(.command), !hasMarkedText(), window?.firstResponder === self {
            onCommit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 文字ツールでクリックした所に出す入力欄。確定すると文字レイヤーを作る（文字レイヤーをクリックしたら、その中身を直す）。
/// 入力欄は描く文字と同じフォント・大きさ・向きで基準点に重ねるので、変換中の文字も含めてそのまま見本になる。
/// 縦書きは NSTextView の縦の組版（右から左へ列が進む）を使い、入力欄の右上を基準点に合わせる
@MainActor
final class TextEntryController: NSObject, NSTextViewDelegate {
    private weak var canvas: CanvasView?
    private(set) var field: TextEntryView?
    /// 基準点（キャンバス座標）。横書きは 1 行目の左上、縦書きは 1 列目の右上
    private var origin: CGPoint = .zero
    /// 直している文字レイヤー（新しく作るときは nil）
    private var editingID: UUID?
    private var originalContent: TextContent?
    /// 入力を始めたときの描画色（直している間に描画色を変えたら、その色にする）
    private var colorAtBegin = SIMD3<Float>(0, 0, 0)
    private var finishing = false

    init(canvas: CanvasView) {
        self.canvas = canvas
    }

    var isActive: Bool { field != nil }

    func begin(at canvasPoint: CGPoint) {
        guard let canvas else { return }
        finish(commit: true)
        let editor = canvas.editor
        if let id = editor.textLayer(at: canvasPoint), let content = editor.doc.node(id)?.text {
            editingID = id
            originalContent = content
            origin = content.origin
            editor.textSettings = content.settings
            editor.setActiveLayer(id)
            editor.hiddenTextLayerID = id
        } else {
            editingID = nil
            originalContent = nil
            origin = canvasPoint
        }
        colorAtBegin = editor.mainColor
        let tv = TextEntryView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        if let tc = tv.textContainer {
            tc.lineFragmentPadding = 0
            tc.widthTracksTextView = false
            tc.heightTracksTextView = false
            tc.containerSize = NSSize(width: 1e6, height: 1e6)
        }
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.maxSize = NSSize(width: 1e6, height: 1e6)
        tv.delegate = self
        tv.onCommit = { [weak self] in self?.finish(commit: true) }
        tv.wantsLayer = true
        tv.layer?.borderWidth = 1
        tv.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        tv.string = originalContent?.string ?? ""
        field = tv
        canvas.addSubview(tv)
        updateAppearance()
        canvas.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
    }

    /// 今の入力から作る文字の中身
    private func currentContent(_ editor: Editor, string: String) -> TextContent {
        var color = editor.mainColor
        if let o = originalContent, editor.mainColor == colorAtBegin { color = o.color }
        return TextContent(string: string, settings: editor.textSettings, color: color, origin: origin)
    }

    /// 表示の倍率・描画色・設定に合わせて、入力欄の文字の大きさ・向き・位置を直す（変換中の文字も含めた大きさにする）
    func updateAppearance() {
        guard let canvas, let tv = field, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let editor = canvas.editor
        let content = currentContent(editor, string: tv.string)
        let vertical = editor.textSettings.vertical
        let zoom = max(canvas.zoom, 0.01)
        let ct = CTFontCreateCopyWithAttributes(editor.textSettings.font, CTFontGetSize(editor.textSettings.font) * zoom, nil, nil)
        let font = ct as NSFont
        let c = content.color
        let color = NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        // 字間・行間も描く文字と同じにする（行間は行の下に足す。詰めるときは行の高さを決める）
        let natural = TextRasterizer.lineHeight(ct)
        let spacing = CGFloat(min(max(editor.textSettings.lineSpacing, TextSettings.lineSpacingRange.lowerBound), TextSettings.lineSpacingRange.upperBound))
        let para = NSMutableParagraphStyle()
        if spacing >= 1 {
            para.lineSpacing = natural * (spacing - 1)
        } else {
            para.minimumLineHeight = natural * spacing
            para.maximumLineHeight = natural * spacing
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color,
                                                    .kern: editor.textSettings.kern * zoom, .paragraphStyle: para]
        tv.insertionPointColor = color
        tv.typingAttributes = attrs
        if let storage = tv.textStorage, storage.length > 0 {
            // 変換中の下線などは残すよう、足すだけにする
            storage.beginEditing()
            storage.addAttributes(attrs, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        let wantOrientation: NSLayoutManager.TextLayoutOrientation = vertical ? .vertical : .horizontal
        if tv.layoutOrientation != wantOrientation { tv.setLayoutOrientation(wantOrientation) }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let lineHeight = ceil(TextRasterizer.lineHeight(ct))
        // 次の文字とカーソルが見えるよう、文字の進む向きに少し余白をとる
        let extra = max(8, font.pointSize * 0.6)
        let p = origin.applying(canvas.canvasToView)
        if vertical {
            // used は組む向き（縦）を横にとった値。列の並び（幅）は used.height、列の長さは used.width
            let w = max(ceil(used.height), lineHeight)
            let h = ceil(used.width) + extra
            tv.frame = NSRect(x: p.x - w, y: p.y, width: w, height: h)
        } else {
            let w = ceil(used.width) + extra
            let h = max(ceil(used.height), lineHeight)
            tv.frame = NSRect(x: p.x, y: p.y, width: w, height: h)
        }
    }

    /// 入力を終える。commit なら文字レイヤーを作る・直す。refocus ならキャンバスにフォーカスを戻す（単キーのショートカットが効くように）
    func finish(commit: Bool, refocus: Bool = true) {
        guard let canvas, let tv = field, !finishing else { return }
        finishing = true
        defer { finishing = false }
        // 変換中の文字は、そのまま確定してから読む（IME の側の状態は捨てる）
        if tv.hasMarkedText() {
            tv.unmarkText()
            tv.inputContext?.discardMarkedText()
        }
        let editor = canvas.editor
        let text = tv.string
        let content = currentContent(editor, string: text)
        let editing = editingID
        field = nil
        editingID = nil
        originalContent = nil
        tv.delegate = nil
        tv.onCommit = nil
        tv.removeFromSuperview()
        editor.hiddenTextLayerID = nil
        if refocus { canvas.window?.makeFirstResponder(canvas) }
        if commit {
            let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if let id = editing {
                if empty { editor.deleteTextLayer(id) } else { editor.setText(content, layerID: id) }
            } else if !empty {
                editor.addTextLayer(content)
            }
        }
        canvas.overlay.needsDisplay = true
        canvas.requestDisplay()
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        updateAppearance()
    }

    /// 変換中の文字が変わったとき（textDidChange が来ないことがある）も大きさを合わせる
    func textViewDidChangeSelection(_ notification: Notification) {
        updateAppearance()
    }

    func textDidEndEditing(_ notification: Notification) {
        // ほかの所をクリックしてフォーカスが外れたら確定
        finish(commit: true, refocus: false)
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            finish(commit: false)
            return true
        }
        return false
    }
}
