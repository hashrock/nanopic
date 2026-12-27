import NanopicCore
import SwiftUI

/// 見本を裏で 1 枚ずつ描く。描いている間に設定が変わったら、終わってから最新の設定だけを描く
/// （スライダーを動かし続けている間も、操作を止めずに見本が追いつく）
@MainActor
private final class LatestRenderer<Output: Sendable> {
    private typealias Request = (render: @Sendable () -> Output, apply: @MainActor (Output) -> Void)
    private var pending: Request?
    private var isRunning = false

    func request(_ render: @escaping @Sendable () -> Output, apply: @escaping @MainActor (Output) -> Void) {
        pending = (render, apply)
        guard !isRunning else { return }
        isRunning = true
        Task {
            while let next = pending {
                pending = nil
                next.apply(await Task.detached(priority: .userInitiated, operation: next.render).value)
            }
            isRunning = false
        }
    }
}

/// ブラシの見本: 今の設定で、筆圧を上げて下げる S 字のストロークを描く（設定を変えるたびに描き直す）
public struct BrushStrokePreview: View {
    let editor: Editor
    let brush: BrushSettings
    let eraser: Bool
    @State private var image: CGImage?
    @State private var scale = 1.0
    @State private var renderer = LatestRenderer<(image: CGImage, scale: Double)?>()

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
        .onChange(of: Key(brush: brush, eraser: eraser, color: editor.mainColor), initial: true) { _, key in
            let tips = editor.tips, width = Int(Self.size.width * 2), height = Int(Self.size.height * 2)
            renderer.request {
                BrushPreview.stroke(key.brush, eraser: key.eraser, tips: tips, width: width, height: height, color: key.color)
            } apply: { result in
                image = result?.image
                scale = result?.scale ?? 1
            }
        }
    }
}

/// 線の補正の見本: じゃかじゃかと往復させた同じ動きを、補正なしと今の設定で描いて並べる（設定を変えるたびに描き直す）
public struct BrushHandlingPreview: View {
    let editor: Editor
    let brush: BrushSettings
    @State private var image: CGImage?
    @State private var renderer = LatestRenderer<CGImage?>()

    private struct Key: Equatable {
        var brush: BrushSettings
        var color: SIMD3<Float>
    }

    private static let size = CGSize(width: 232, height: 120)

    public init(editor: Editor, brush: BrushSettings) {
        self.editor = editor
        self.brush = brush
    }

    public var body: some View {
        ZStack {
            Color.white
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.medium)
            }
            VStack(alignment: .leading, spacing: 0) {
                label("補正なし")
                label("今の設定")
            }
        }
        .frame(height: Self.size.height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.gray.opacity(0.35), lineWidth: 0.5))
        .onChange(of: Key(brush: brush, color: editor.mainColor), initial: true) { _, key in
            let tips = editor.tips, width = Int(Self.size.width * 2), height = Int(Self.size.height * 2)
            renderer.request {
                BrushPreview.handling(key.brush, tips: tips, width: width, height: height, color: key.color)
            } apply: { image = $0 }
        }
    }

    /// 上下半分ずつの左上に出す（下地がいつも白なので、文字の色も固定）
    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(Color(white: 0.45))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
