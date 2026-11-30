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
            Text("クリックした所に文字を入力\nReturn で確定、Esc で取り消し").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - キャンバスの上の入力欄

/// 文字ツールでクリックした所に出す入力欄。確定すると編集レイヤーに描く
@MainActor
final class TextEntryController: NSObject, NSTextFieldDelegate {
    private weak var canvas: CanvasView?
    private(set) var field: NSTextField?
    /// 文字の左上（キャンバス座標）
    private var origin: CGPoint = .zero
    private var finishing = false

    init(canvas: CanvasView) {
        self.canvas = canvas
    }

    var isActive: Bool { field != nil }

    func begin(at canvasPoint: CGPoint) {
        guard let canvas else { return }
        finish(commit: true)
        guard canvas.editor.canPaintOnActiveLayer else {
            NSSound.beep()
            return
        }
        origin = canvasPoint
        let f = NSTextField(string: "")
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.isEditable = true
        f.usesSingleLineMode = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.delegate = self
        f.wantsLayer = true
        f.layer?.borderWidth = 1
        f.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        field = f
        canvas.addSubview(f)
        updateAppearance()
        canvas.window?.makeFirstResponder(f)
    }

    /// 表示の倍率・描画色・設定に合わせて、入力欄の文字の大きさと位置を直す
    func updateAppearance() {
        guard let canvas, let f = field else { return }
        let editor = canvas.editor
        let zoom = max(canvas.zoom, 0.01)
        let ct = CTFontCreateCopyWithAttributes(editor.textSettings.font, CTFontGetSize(editor.textSettings.font) * zoom, nil, nil)
        let font = ct as NSFont
        f.font = font
        let c = editor.mainColor
        f.textColor = NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        let text = f.stringValue.isEmpty ? " " : f.stringValue
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        let lineHeight = ceil(TextRasterizer.lineHeight(ct))
        // 入力欄の中で文字が始まる位置（セルの余白と行の余白）だけずらして、描く位置と揃える
        let inset = f.cell?.titleRect(forBounds: NSRect(x: 0, y: 0, width: 1000, height: lineHeight + 4)).origin ?? .zero
        let p = origin.applying(canvas.canvasToView)
        let pad: CGFloat = 2
        f.frame = NSRect(x: p.x - inset.x - pad, y: p.y - inset.y,
                         width: ceil(textWidth) + inset.x * 2 + pad * 2 + max(8, font.pointSize * 0.5),
                         height: lineHeight + inset.y * 2 + 2)
    }

    /// 入力を終える。commit なら描く。refocus ならキャンバスにフォーカスを戻す（単キーのショートカットが効くように）
    func finish(commit: Bool, refocus: Bool = true) {
        guard let canvas, let f = field, !finishing else { return }
        finishing = true
        defer { finishing = false }
        let text = f.stringValue
        field = nil
        f.delegate = nil
        f.removeFromSuperview()
        if refocus { canvas.window?.makeFirstResponder(canvas) }
        if commit { canvas.editor.drawText(text, at: origin) }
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
        case #selector(NSResponder.cancelOperation(_:)):
            finish(commit: false)
            return true
        default:
            return false
        }
    }
}
