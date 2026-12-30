import NanopicCore
import SwiftUI

/// 筆圧カーブの設定。左の図の点をドラッグしてカーブを変え、右の欄で試し描きして「適用」で決める。
/// 適用するまで、キャンバスに描く線は変わらない（Mac は設定の「ペン」タブ、iPad はシートで出す）
public struct PressureCurveEditor: View {
    let editor: Editor
    let applied: PressureCurve
    let onApply: (PressureCurve) -> Void
    /// 閉じる処理。nil なら閉じずに、適用してあるカーブに戻す
    let onCancel: (() -> Void)?

    @State private var draft: PressureCurve
    @State private var selected: Int?
    @State private var strokes: [BrushPreview.TrialStroke] = []
    /// 試し描き中のペンの筆圧（カーブを通す前）。図に今の位置を出す
    @State private var live: Double?
    /// 試し描きの線が変わるたびに増やす
    @State private var revision = 0
    @State private var image: CGImage?
    @State private var renderer = LatestRenderer<CGImage?>()

    private static let graphSize: CGFloat = 232
    #if os(macOS)
    private static let padWidth: CGFloat = 240
    private static let presetHeight: CGFloat = 24
    private static let presetFont = Font.caption
    #else
    private static let padWidth: CGFloat = 300
    private static let presetHeight: CGFloat = 36
    private static let presetFont = Font.footnote
    #endif
    private static let gap: CGFloat = 12
    private static var padHeight: CGFloat { graphSize - presetHeight - gap }

    private struct Key: Equatable {
        var curve: PressureCurve
        var brush: BrushSettings
        var revision: Int
    }

    public init(editor: Editor, applied: PressureCurve, onApply: @escaping (PressureCurve) -> Void, onCancel: (() -> Void)? = nil) {
        self.editor = editor
        self.applied = applied
        self.onApply = onApply
        self.onCancel = onCancel
        _draft = State(initialValue: applied)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("筆圧カーブ").font(.headline)
            // iPad で画面を分けて幅が足りないときは縦に積む
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) { graph; trialColumn }
                VStack(alignment: .leading, spacing: 16) { graph; trialColumn }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("キャンセル", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(onCancel == nil && draft == applied)
                Button("適用") { onApply(draft) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(onCancel == nil && draft == applied)
            }
        }
        .padding(16)
        .onChange(of: Key(curve: draft, brush: editor.currentBrush, revision: revision), initial: true) { _, key in
            render(key)
        }
        // 設定ウインドウは閉じても中身が残るので、適用しなかったカーブと試し描きを捨てる
        .onDisappear {
            guard onCancel == nil else { return }
            cancel()
            clear()
        }
    }

    private func cancel() {
        if let onCancel {
            onCancel()
        } else {
            draft = applied
            selected = nil
        }
    }

    // MARK: - 図

    private var graph: some View {
        PressureCurveGraph(curve: $draft, selected: $selected, live: live)
            .frame(width: Self.graphSize, height: Self.graphSize)
    }

    // MARK: - プリセットと試し描き

    private var trialColumn: some View {
        VStack(spacing: Self.gap) {
            HStack(spacing: 6) {
                preset("やわらかい", .soft)
                preset("標準", .standard)
                preset("リニア", .linear)
                preset("かたい", .hard)
            }
            .frame(height: Self.presetHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            trialPad
        }
        .frame(width: Self.padWidth)
    }

    private func preset(_ name: LocalizedStringKey, _ curve: PressureCurve) -> some View {
        Toggle(isOn: Binding(get: { draft == curve }, set: { _ in
            draft = curve
            selected = nil
        })) {
            Text(name).font(Self.presetFont).lineLimit(1).minimumScaleFactor(0.7)
        }
        .toggleStyle(.button)
    }

    private var trialPad: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.white
            if let image {
                Image(decorative: image, scale: 1).resizable()
                    // まだ試していないときの線は薄く出す
                    .opacity(strokes.isEmpty ? 0.35 : 1)
            }
            TrialInputView(onEvent: receive)
                .accessibilityLabel(Text("試し描き"))
            if !strokes.isEmpty {
                Button(action: clear) { Image(systemName: "trash").foregroundStyle(Color(white: 0.35)).padding(8) }
                    .buttonStyle(.plain)
                    .help("試し描きを消す")
                    .accessibilityLabel(Text("試し描きを消す"))
            }
        }
        .frame(width: Self.padWidth, height: Self.padHeight)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.35), lineWidth: 0.5))
    }

    private func clear() {
        strokes = []
        live = nil
        revision += 1
    }

    private func receive(_ event: TrialEvent) {
        switch event {
        case let .began(input, isPen):
            strokes.append(BrushPreview.TrialStroke(samples: [input], isPen: isPen))
            live = isPen ? input.pressure : nil
        case let .moved(inputs):
            guard let i = strokes.indices.last, let last = inputs.last else { return }
            strokes[i].samples += inputs
            live = strokes[i].isPen ? last.pressure : nil
        case .ended:
            live = nil
        }
        revision += 1
    }

    private func render(_ key: Key) {
        let width = Self.padWidth, height = Self.padHeight
        let shown = strokes.isEmpty ? [BrushPreview.trialSample(width: Double(width), height: Double(height))] : strokes
        let tips = editor.tips
        renderer.request {
            // 下地がいつも白なので、線の色も固定する
            BrushPreview.trial(key.brush, strokes: shown, curve: key.curve, tips: tips, width: Int(width), height: Int(height),
                               scale: 2, color: SIMD3(0.1, 0.1, 0.12))
        } apply: { image = $0 }
    }
}

/// カーブの図。横がペンの筆圧、縦が線に使う筆圧。点をドラッグして動かす（点のない所を押すと、真ん中の点がそこへ動く）
private struct PressureCurveGraph: View {
    @Binding var curve: PressureCurve
    @Binding var selected: Int?
    let live: Double?

    /// ドラッグ中の点と、指先から点までのずれ
    @State private var grab: (index: Int, offset: CGSize)?
    @GestureState private var dragging = false

    /// 端の点が切れないように空ける幅
    private static let inset: CGFloat = 14
    /// 点をつかめる距離（指でも届く広さ）
    private static let reach: CGFloat = 30

    var body: some View {
        GeometryReader { geo in
            let plot = CGRect(origin: .zero, size: geo.size).insetBy(dx: Self.inset, dy: Self.inset)
            Canvas { ctx, _ in draw(ctx, plot) }
                .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($dragging) { _, state, _ in state = true }
                        .onChanged { drag($0, plot) }
                )
        }
        // 途中で打ち切られたときも放す
        .onChange(of: dragging) { _, now in if !now { grab = nil } }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space], phases: [.down, .repeat], action: press)
        .accessibilityElement()
        .accessibilityLabel(Text("筆圧カーブ"))
        .accessibilityValue(Text(accessibilityValue))
    }

    private var accessibilityValue: String {
        guard let i = selected else { return "" }
        let p = curve.points[i]
        let number = i + 1, x = Int((p.x * 100).rounded()), y = Int((p.y * 100).rounded())
        return L("点 \(number): 筆圧 \(x)% → \(y)%")
    }

    private func position(_ x: Double, _ y: Double, _ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + r.width * x, y: r.maxY - r.height * y)
    }

    private func drag(_ v: DragGesture.Value, _ r: CGRect) {
        if grab == nil {
            var best: (index: Int, offset: CGSize)?
            var distance = Self.reach
            for (i, p) in curve.points.enumerated() {
                let q = position(p.x, p.y, r)
                let d = hypot(q.x - v.startLocation.x, q.y - v.startLocation.y)
                if d < distance {
                    distance = d
                    best = (i, CGSize(width: q.x - v.startLocation.x, height: q.y - v.startLocation.y))
                }
            }
            grab = best ?? (1, .zero)
            selected = grab?.index
        }
        guard let g = grab else { return }
        curve = curve.moving(g.index, toX: Double((v.location.x + g.offset.width - r.minX) / r.width),
                             y: Double((r.maxY - v.location.y - g.offset.height) / r.height))
    }

    /// 矢印キーで選んだ点を動かし、スペースで次の点を選ぶ
    private func press(_ key: KeyPress) -> KeyPress.Result {
        if key.key == .space {
            selected = ((selected ?? -1) + 1) % curve.points.count
            return .handled
        }
        let i = selected ?? 1
        selected = i
        let step = 0.02
        var p = curve.points[i]
        switch key.key {
        case .leftArrow: p.x -= step
        case .rightArrow: p.x += step
        case .upArrow: p.y += step
        case .downArrow: p.y -= step
        default: return .ignored
        }
        curve = curve.moving(i, toX: p.x, y: p.y)
        return .handled
    }

    private func draw(_ ctx: GraphicsContext, _ r: CGRect) {
        var grid = Path()
        for k in 0...4 {
            let f = Double(k) / 4
            grid.move(to: position(f, 0, r)); grid.addLine(to: position(f, 1, r))
            grid.move(to: position(0, f, r)); grid.addLine(to: position(1, f, r))
        }
        ctx.stroke(grid, with: .color(.gray.opacity(0.2)), lineWidth: 0.5)
        var diagonal = Path()
        diagonal.move(to: position(0, 0, r))
        diagonal.addLine(to: position(1, 1, r))
        ctx.stroke(diagonal, with: .color(.gray.opacity(0.35)), lineWidth: 1)

        var line = Path()
        for i in 0...96 {
            let x = Double(i) / 96
            let q = position(x, curve.value(at: x), r)
            if i == 0 { line.move(to: q) } else { line.addLine(to: q) }
        }
        ctx.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

        func dot(_ q: CGPoint, _ radius: CGFloat, _ color: Color) {
            ctx.fill(Path(ellipseIn: CGRect(x: q.x - radius, y: q.y - radius, width: radius * 2, height: radius * 2)), with: .color(color))
        }
        for (i, p) in curve.points.enumerated() {
            let q = position(p.x, p.y, r)
            dot(q, 9, .accentColor)
            if i != selected { dot(q, 6.5, .white) }
        }
        if let live { dot(position(live, curve.value(at: live), r), 5, .red) }
    }
}

// MARK: - 試し描きの入力（SwiftUI のジェスチャーでは筆圧が取れない）

private enum TrialEvent {
    case began(StrokeInput, isPen: Bool)
    case moved([StrokeInput])
    case ended
}

#if os(macOS)
private struct TrialInputView: NSViewRepresentable {
    let onEvent: (TrialEvent) -> Void

    func makeNSView(context: Context) -> InputView { InputView() }
    func updateNSView(_ view: InputView, context: Context) { view.onEvent = onEvent }

    final class InputView: NSView {
        var onEvent: (TrialEvent) -> Void = { _ in }

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

        private func input(_ e: NSEvent) -> StrokeInput {
            let p = convert(e.locationInWindow, from: nil)
            return StrokeInput(x: Double(p.x), y: Double(p.y), pressure: e.subtype == .tabletPoint ? Double(e.pressure) : 1, time: e.timestamp)
        }

        override func mouseDown(with event: NSEvent) { onEvent(.began(input(event), isPen: event.subtype == .tabletPoint)) }
        override func mouseDragged(with event: NSEvent) { onEvent(.moved([input(event)])) }
        override func mouseUp(with event: NSEvent) { onEvent(.ended) }
    }
}
#else
private struct TrialInputView: UIViewRepresentable {
    let onEvent: (TrialEvent) -> Void

    func makeUIView(context: Context) -> InputView {
        let v = InputView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = false
        return v
    }

    func updateUIView(_ view: InputView, context: Context) { view.onEvent = onEvent }

    final class InputView: UIView {
        var onEvent: (TrialEvent) -> Void = { _ in }

        /// 描いている間に、シートのドラッグやスクロールに取られないようにする
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { false }

        private func input(_ t: UITouch) -> StrokeInput {
            let p = t.preciseLocation(in: self)
            let pressure = t.type == .pencil && t.maximumPossibleForce > 0
                ? StrokeInput.applePencilPressure(force: Double(t.force), maximum: Double(t.maximumPossibleForce)) : 1
            return StrokeInput(x: Double(p.x), y: Double(p.y), pressure: pressure, time: t.timestamp)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = touches.first else { return }
            onEvent(.began(input(t), isPen: t.type == .pencil))
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = touches.first else { return }
            onEvent(.moved((event?.coalescedTouches(for: t) ?? [t]).map(input)))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { onEvent(.ended) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { onEvent(.ended) }
    }
}
#endif
