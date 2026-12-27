import NanopicCore
import SwiftUI

/// ブラシの見本: 今の設定で、筆圧を上げて下げる S 字のストロークを描く（設定を変えるたびに描き直す）
public struct BrushStrokePreview: View {
    let editor: Editor
    let brush: BrushSettings
    let eraser: Bool
    @State private var image: CGImage?
    @State private var scale = 1.0

    private struct Key: Equatable {
        var brush: BrushSettings
        var eraser: Bool
        var color: SIMD3<Float>
    }

    private static let size = CGSize(width: 232, height: 84)

    public init(editor: Editor, brush: BrushSettings, eraser: Bool) {
        self.editor = editor
        self.brush = brush
        self.eraser = eraser
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack {
                Color.white
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                }
            }
            .frame(height: Self.size.height)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.gray.opacity(0.35), lineWidth: 0.5))
            .help("今の設定で、筆圧を弱→強→弱に変えて描いた見本")
            if scale < 0.999 {
                Text(LFormat("大きいブラシなので %.0f%% に縮めて表示", scale * 100))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .task(id: Key(brush: brush, eraser: eraser, color: editor.mainColor)) {
            // スライダーを動かしている間は描き直しを少し待つ
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let r = BrushPreview.stroke(brush, eraser: eraser, source: editor, width: Int(Self.size.width * 2),
                                        height: Int(Self.size.height * 2), color: editor.mainColor)
            image = r?.image
            scale = r?.scale ?? 1
        }
    }
}
