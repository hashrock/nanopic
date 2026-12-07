import AppKit
import NanopicCore
import SwiftUI

// MARK: - 文字ツールの設定

struct TextOptionsView: View {
    @Binding var settings: TextSettings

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
            Text("クリックした所に文字レイヤーを作る。文字レイヤーをクリックすると直せる\n⌥Return で改行、Return で確定、Esc で取り消し")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - キャンバスの上の入力欄

/// 文字ツールでクリックした所に出す入力欄。確定すると文字レイヤーを作る（文字レイヤーをクリックしたら、その中身を直す）。
/// 横書きは入力欄の文字がそのまま見本になる（描く位置と揃える）。縦書きは入力欄を基準点の左に小さく出し、
/// 縦に組んだ見本をキャンバスに重ねる（OverlayView が previewImage を描く）
@MainActor
final class TextEntryController: NSObject, NSTextFieldDelegate {
    private weak var canvas: CanvasView?
    private(set) var field: NSTextField?
    /// 基準点（キャンバス座標）。横書きは 1 行目の左上、縦書きは 1 列目の右上
    private var origin: CGPoint = .zero
    /// 直している文字レイヤー（新しく作るときは nil）
    private var editingID: UUID?
    private var originalContent: TextContent?
    /// 入力を始めたときの描画色（直している間に描画色を変えたら、その色にする）
    private var colorAtBegin = SIMD3<Float>(0, 0, 0)
    private var finishing = false
    /// 縦書きの見本（キャンバス座標の範囲つき）
    private(set) var previewImage: (image: CGImage, bounds: IntRect)?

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
        let f = NSTextField(string: originalContent?.string ?? "")
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.isEditable = true
        f.usesSingleLineMode = false
        f.cell?.wraps = false
        f.cell?.isScrollable = false
        f.lineBreakMode = .byClipping
        f.delegate = self
        f.wantsLayer = true
        f.layer?.borderWidth = 1
        f.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        field = f
        canvas.addSubview(f)
        updateAppearance()
        canvas.window?.makeFirstResponder(f)
        f.currentEditor()?.selectedRange = NSRange(location: (f.stringValue as NSString).length, length: 0)
    }

    /// 今の入力から作る文字の中身
    private func currentContent(_ editor: Editor, string: String) -> TextContent {
        var color = editor.mainColor
        if let o = originalContent, editor.mainColor == colorAtBegin { color = o.color }
        return TextContent(string: string, settings: editor.textSettings, color: color, origin: origin)
    }

    /// 表示の倍率・描画色・設定に合わせて、入力欄の文字の大きさと位置を直す
    func updateAppearance() {
        guard let canvas, let f = field else { return }
        let editor = canvas.editor
        let content = currentContent(editor, string: f.stringValue)
        let vertical = editor.textSettings.vertical
        let zoom = max(canvas.zoom, 0.01)
        let ct: CTFont
        if vertical {
            // 縦書きは、入力欄はふつうの大きさの横書きにして、見本を重ねる
            ct = CTFontCreateCopyWithAttributes(editor.textSettings.font, 14, nil, nil)
            f.drawsBackground = true
            f.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.85)
            f.textColor = .textColor
        } else {
            ct = CTFontCreateCopyWithAttributes(editor.textSettings.font, CTFontGetSize(editor.textSettings.font) * zoom, nil, nil)
            f.drawsBackground = false
            let c = content.color
            f.textColor = NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        }
        let font = ct as NSFont
        f.font = font
        let lines = (f.stringValue.isEmpty ? " " : f.stringValue).components(separatedBy: .newlines)
        let textWidth = lines.map { ($0.isEmpty ? " " : $0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let lineHeight = ceil(TextRasterizer.lineHeight(ct))
        let height = lineHeight * CGFloat(lines.count)
        // 入力欄の中で文字が始まる位置（セルの余白と行の余白）だけずらして、描く位置と揃える
        let inset = f.cell?.titleRect(forBounds: NSRect(x: 0, y: 0, width: 1000, height: height + 4)).origin ?? .zero
        let p = origin.applying(canvas.canvasToView)
        let pad: CGFloat = 2
        let width = ceil(textWidth) + inset.x * 2 + pad * 2 + max(8, font.pointSize * 0.5)
        if vertical {
            // 基準点（右上）の左に置く。見本の 1 列目と重ならないよう、文字の大きさの分だけ離す
            let gap = CGFloat(editor.textSettings.size) * zoom + 8
            f.frame = NSRect(x: p.x - gap - width, y: p.y, width: width, height: height + inset.y * 2 + 2)
            previewImage = f.stringValue.isEmpty ? nil : Editor.textPreviewImage(content)
        } else {
            f.frame = NSRect(x: p.x - inset.x - pad, y: p.y - inset.y, width: width, height: height + inset.y * 2 + 2)
            previewImage = nil
        }
        canvas.overlay.needsDisplay = true
    }

    /// 入力を終える。commit なら文字レイヤーを作る・直す。refocus ならキャンバスにフォーカスを戻す（単キーのショートカットが効くように）
    func finish(commit: Bool, refocus: Bool = true) {
        guard let canvas, let f = field, !finishing else { return }
        finishing = true
        defer { finishing = false }
        let editor = canvas.editor
        let text = f.stringValue
        let content = currentContent(editor, string: text)
        let editing = editingID
        field = nil
        previewImage = nil
        editingID = nil
        originalContent = nil
        f.delegate = nil
        f.removeFromSuperview()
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

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        updateAppearance()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // ほかの所をクリックしてフォーカスが外れたら確定
        finish(commit: true, refocus: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finish(commit: true)
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            // ⌥Return で改行
            textView.insertText("\n", replacementRange: textView.selectedRange())
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finish(commit: false)
            return true
        default:
            return false
        }
    }
}
