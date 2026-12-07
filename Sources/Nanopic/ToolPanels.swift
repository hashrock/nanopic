import NanopicCore
import NanopicUI
import SwiftUI

// MARK: - ツールバー（ウィンドウの端。左右は設定で選ぶ）

struct ToolBarView: View {
    let state: AppState
    @Bindable var editor: Editor
    @State private var editingShortcut: Tool?

    /// リグモードでは描くツールを出さない
    private var visibleGroups: [[Tool]] {
        state.mode == .rig ? [AppState.rigTools] : groups
    }

    private let groups: [[Tool]] = [
        [.brush, .eraser, .fill, .lassoFill, .lassoErase, .text, .eyedropper],
        [.selectRect, .selectEllipse, .lasso, .wand],
        [.object, .move, .transform],
        [.hand, .zoom],
    ]

    var body: some View {
        VStack(spacing: 4) {
            ForEach(visibleGroups.indices, id: \.self) { gi in
                ForEach(visibleGroups[gi], id: \.self) { tool in
                    Button {
                        editor.selectTool(tool)
                    } label: {
                        Image(systemName: tool.symbol)
                            .font(.system(size: 15))
                            .frame(width: 32, height: 30)
                            .background(editor.tool == tool ? Color.accentColor.opacity(0.35) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(state.shortcutLabel(.tool(tool)).map { "\(tool.displayName) (\($0))" } ?? tool.displayName)
                    .contextMenu {
                        if Tool.assignable.contains(tool) {
                            Button("ショートカットを設定…") { editingShortcut = tool }
                        }
                    }
                    .popover(isPresented: Binding(get: { editingShortcut == tool }, set: { if !$0 { editingShortcut = nil } }),
                             arrowEdge: state.panelLayout[.tools].side == .left ? .trailing : .leading) {
                        ShortcutPopover(state: state, title: tool.displayName, target: .tool(tool))
                    }
                }
                if gi < visibleGroups.count - 1 { Divider().frame(width: 28) }
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .frame(width: 44)
    }

}

// MARK: - 共通部品

// MARK: - ツールプロパティ

struct ToolOptionsView: View {
    let state: AppState
    @Bindable var editor: Editor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(editor.tool.displayName)
                        .font(.headline)
                    ShortcutBadge(state: state, target: .tool(editor.tool))
                }
                switch editor.tool {
                case .brush, .eraser:
                    BrushOptionsView(state: state, editor: editor)
                case .fill:
                    FillOptionsView(settings: $editor.fillSettings, showExpand: true)
                case .wand:
                    FillOptionsView(settings: $editor.wandSettings, showExpand: true)
                    selectionHelp
                case .lassoFill, .lassoErase:
                    Toggle("アンチエイリアス", isOn: $editor.lassoFillAntialias).font(.caption)
                    Text(editor.tool == .lassoFill ? L("囲んだ範囲を描画色で塗る") : L("囲んだ範囲を消す"))
                        .font(.caption).foregroundStyle(.secondary)
                case .selectRect, .selectEllipse, .lasso:
                    Toggle("アンチエイリアス", isOn: $editor.selectionAntialias).font(.caption)
                    selectionHelp
                    selectionButtons
                case .move, .transform:
                    TransformOptionsView(editor: editor)
                case .eyedropper:
                    Text("クリックで表示色を取得\n⌘+クリックで編集レイヤーから取得").font(.caption).foregroundStyle(.secondary)
                case .hand:
                    Text("ドラッグでスクロール\nトラックパッド: 2本指でスクロール、ピンチでズーム、回転ジェスチャーで回転").font(.caption).foregroundStyle(.secondary)
                case .zoom:
                    Text("左右にドラッグでズーム").font(.caption).foregroundStyle(.secondary)
                case .text:
                    TextOptionsView(settings: $editor.textSettings)
                case .object:
                    ObjectOptionsView(editor: editor)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var selectionHelp: some View {
        Text("Shift: 追加 / Option: 削除 / Shift+Option: 共通部分").font(.caption2).foregroundStyle(.secondary)
    }

    private var selectionButtons: some View {
        HStack {
            Button("全選択") { editor.selectAll() }
            Button("解除") { editor.deselect() }
            Button("反転") { editor.invertSelection() }
        }
        .controlSize(.small)
    }
}

struct BrushOptionsView: View {
    let state: AppState
    @Bindable var editor: Editor

    @State private var editingShortcut: UUID?

    private var isEraser: Bool { editor.tool == .eraser }
    private var presets: [BrushSettings] { isEraser ? editor.erasers : editor.brushes }
    private var activeIndex: Int { isEraser ? editor.activeEraserIndex : editor.activeBrushIndex }

    private var brush: Binding<BrushSettings> {
        Binding(get: { editor.currentBrush }, set: { editor.currentBrush = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            presetList
            Divider()
            BrushStrokePreview(editor: editor, brush: brush.wrappedValue, eraser: isEraser)
            SizeSlider(size: brush.size)
            LabeledSlider(label: "サイズのランダム", value: brush.sizeJitter, range: 0...1, scale: 100, suffix: "%")
            LabeledSlider(label: "不透明度", value: brush.opacity, range: 0...1, scale: 100, suffix: "%")
            if !isEraser || true {
                LabeledSlider(label: "硬さ", value: brush.hardness, range: 0...1, scale: 100, suffix: "%")
            }
            LabeledSlider(label: "濃度（フロー）", value: brush.flow, range: 0.01...1, scale: 100, suffix: "%")
            LabeledSlider(label: "間隔", value: brush.spacing, range: 0.02...1, scale: 100, suffix: "%")

            GroupBox("筆圧") {
                VStack(alignment: .leading, spacing: 6) {
                    categoryNote("ペンの押し具合で、太さ・濃さがどう変わるか")
                    PressureCurveView(brush: brush.wrappedValue)
                    Toggle("サイズに影響", isOn: brush.sizePressure).font(.caption)
                    if brush.wrappedValue.sizePressure {
                        LabeledSlider(label: "最小サイズ", value: brush.minSizeRatio, range: 0...1, scale: 100, suffix: "%")
                    }
                    Toggle("不透明度に影響", isOn: brush.opacityPressure).font(.caption)
                    if brush.wrappedValue.opacityPressure {
                        LabeledSlider(label: "最小不透明度", value: brush.minOpacityRatio, range: 0...1, scale: 100, suffix: "%")
                    }
                    LabeledSlider(label: "筆圧カーブ（硬↔軟）", value: Binding(get: { log2(brush.wrappedValue.pressureGamma) },
                                                                          set: { brush.wrappedValue.pressureGamma = pow(2, $0) }),
                                  range: -2...2, format: "%.2f")
                    LabeledSlider(label: "筆圧のならし（入りの遅さ）", value: brush.pressureSmoothing, range: 0...1, scale: 100, suffix: "%")
                    LabeledSlider(label: "抜きの長さ", value: brush.liftTaper, range: 0...1, scale: 100, suffix: "%")
                    LabeledSlider(label: "サイズ変化の滑らかさ", value: Binding(get: { 1 - (brush.wrappedValue.pressureSlope - 0.05) / 1.95 },
                                                                        set: { brush.wrappedValue.pressureSlope = 0.05 + (1 - $0) * 1.95 }),
                                  range: 0...1, scale: 100, suffix: "%")
                }
                .padding(4)
            }

            LabeledSlider(label: "手ブレ補正", value: brush.smoothing, range: 0...1, scale: 100)

            GroupBox("ブラシ先端") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top) {
                        categoryNote("1 つ 1 つのスタンプ（先端）の形と向き。間隔ごとに押して線にする")
                        Spacer()
                        TipShapeView(editor: editor, brush: brush.wrappedValue)
                    }
                    tipGrid
                    LabeledSlider(label: "角度", value: brush.angle, range: -180...180, suffix: "°")
                    LabeledSlider(label: "扁平率", value: brush.roundness, range: 0.05...1, scale: 100, suffix: "%")
                    Toggle("進行方向に回転", isOn: brush.followDirection).font(.caption)
                    LabeledSlider(label: "角度のランダム", value: brush.angleJitter, range: 0...1, scale: 100, suffix: "%")
                }
                .padding(4)
            }

            if !isEraser {
                GroupBox("色混ぜ") {
                    VStack(alignment: .leading, spacing: 6) {
                        categoryNote("下の色を拾って、混ぜながら描く")
                        Toggle("色混ぜを有効にする", isOn: brush.mixEnabled).font(.caption)
                        if brush.wrappedValue.mixEnabled {
                            LabeledSlider(label: "絵の具量", value: brush.paintAmount, range: 0...1, scale: 100, suffix: "%")
                            LabeledSlider(label: "色延び", value: brush.colorStretch, range: 0...1, scale: 100, suffix: "%")
                        }
                    }
                    .padding(4)
                }
                GroupBox("ぼかし") {
                    VStack(alignment: .leading, spacing: 6) {
                        categoryNote("なぞった所の下の絵をぼかす")
                        LabeledSlider(label: "ぼかし強さ", value: brush.blurAmount, range: 0...1, scale: 100, suffix: "%")
                    }
                    .padding(4)
                }
                GroupBox("ゆがみ") {
                    VStack(alignment: .leading, spacing: 6) {
                        categoryNote("なぞった所の絵を押し出す・縮める・ねじる")
                        LabeledSlider(label: "前方（押し出し）", value: brush.warpPush, range: 0...1, scale: 100, suffix: "%")
                        LabeledSlider(label: "縮小 ↔ 膨張", value: brush.warpRadial, range: -1...1, scale: 100, suffix: "%")
                        LabeledSlider(label: "左回転 ↔ 右回転", value: brush.warpTwist, range: -1...1, scale: 100, suffix: "%")
                    }
                    .padding(4)
                }
            }
        }
        .onChange(of: editor.brushes) { _, _ in state.savePreferences() }
        .onChange(of: editor.erasers) { _, _ in state.savePreferences() }
    }

    private func categoryNote(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var presetList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(presets.enumerated()), id: \.element.id) { i, b in
                HStack(spacing: 6) {
                    if let img = editor.tip(b.tipID).previewImage(size: 20) {
                        Image(decorative: img, scale: 1)
                            .renderingMode(.template)
                            .frame(width: 20, height: 20)
                    }
                    Text(LName(b.name)).font(.callout)
                    Spacer()
                    ShortcutBadge(state: state, target: .preset(b.id))
                    Text(String(format: "%.0f", b.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(i == activeIndex ? Color.accentColor.opacity(0.3) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .onTapGesture {
                    if isEraser { editor.activeEraserIndex = i } else { editor.activeBrushIndex = i }
                }
                .popover(isPresented: Binding(get: { editingShortcut == b.id }, set: { if !$0 { editingShortcut = nil } }),
                         arrowEdge: .trailing) {
                    ShortcutPopover(state: state, title: LName(b.name), target: .preset(b.id))
                }
                .contextMenu {
                    Button("ショートカットを設定…") { editingShortcut = b.id }
                    Divider()
                    Button("複製") { duplicate(i) }
                    Button("削除") { delete(i) }.disabled(presets.count <= 1)
                }
            }
            HStack {
                TextField("名前", text: brush.name.localizedName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                Button { duplicate(activeIndex) } label: { Image(systemName: "plus.square.on.square") }
                    .help("ブラシを複製")
                Button { delete(activeIndex) } label: { Image(systemName: "trash") }
                    .disabled(presets.count <= 1)
                    .help("ブラシを削除")
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
        }
    }

    private func duplicate(_ i: Int) {
        var b = presets[i]
        b.id = UUID()
        b.name += " コピー" // l10n:stored
        if isEraser {
            editor.erasers.insert(b, at: i + 1)
            editor.activeEraserIndex = i + 1
        } else {
            editor.brushes.insert(b, at: i + 1)
            editor.activeBrushIndex = i + 1
        }
    }

    private func delete(_ i: Int) {
        guard presets.count > 1 else { return }
        if isEraser {
            editor.erasers.remove(at: i)
            editor.activeEraserIndex = min(editor.activeEraserIndex, editor.erasers.count - 1)
        } else {
            editor.brushes.remove(at: i)
            editor.activeBrushIndex = min(editor.activeBrushIndex, editor.brushes.count - 1)
        }
    }

    private var tipGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 4), count: 5), spacing: 4) {
            ForEach(editor.tips) { tip in
                Group {
                    if let img = tip.previewImage(size: 30) {
                        Image(decorative: img, scale: 1).renderingMode(.template)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 32, height: 32)
                .background(brush.wrappedValue.tipID == tip.id ? Color.accentColor.opacity(0.35) : Color.gray.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .onTapGesture { brush.wrappedValue.tipID = tip.id }
                .help(LName(tip.name))
            }
            Button {
                state.importBrushTip()
            } label: {
                Image(systemName: "photo.badge.plus").frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .background(Color.gray.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .help("画像からブラシ先端を読み込み")
        }
    }
}

/// オブジェクト選択の設定: 選んでいる文字レイヤーの中身をその場で変える（続けて変えたものは取り消し 1 回分）
struct ObjectOptionsView: View {
    @Bindable var editor: Editor

    var body: some View {
        let _ = editor.revision
        VStack(alignment: .leading, spacing: 10) {
            if let layer = editor.doc.activeLayer, let t = layer.text {
                Text(layer.name).font(.caption.bold()).lineLimit(1)
                TextOptionsView(settings: Binding(get: { t.settings }, set: { s in
                    guard var c = editor.doc.node(layer.id)?.text else { return }
                    c.settings = s
                    editor.setText(c, layerID: layer.id, coalesceKey: "object-\(layer.id)")
                }), showsHelp: false)
                Button("描画色にする") {
                    guard var c = editor.doc.node(layer.id)?.text else { return }
                    c.color = editor.mainColor
                    editor.setText(c, layerID: layer.id)
                }
                .controlSize(.small)
                .disabled(t.color == editor.mainColor)
            }
            Text("文字レイヤーをクリックで選ぶ。ドラッグ・矢印キーで移動、ダブルクリックで文字を直す\n⌘⇧+クリック（どのツールでも）で、その画素のレイヤーを選ぶ")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// ブラシの見本: 今の設定で、筆圧を上げて下げる S 字のストロークを描く（設定を変えるたびに描き直す）
struct BrushStrokePreview: View {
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

    static let size = CGSize(width: 232, height: 84)

    var body: some View {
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

/// 筆圧の曲線: 横が筆圧、縦が太さ（青）と不透明度（橙）の割合
struct PressureCurveView: View {
    let brush: BrushSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Canvas { ctx, size in
                let r = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
                ctx.stroke(Path(r), with: .color(.gray.opacity(0.3)), lineWidth: 0.5)
                for k in 1..<4 {
                    let x = r.minX + r.width * CGFloat(k) / 4
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: r.minY)); $0.addLine(to: CGPoint(x: x, y: r.maxY)) },
                               with: .color(.gray.opacity(0.15)), lineWidth: 0.5)
                }
                func curve(_ f: (Double) -> Double) -> Path {
                    Path { p in
                        for i in 0...48 {
                            let u = Double(i) / 48
                            let pt = CGPoint(x: r.minX + r.width * u, y: r.maxY - r.height * min(max(f(u), 0), 1))
                            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                        }
                    }
                }
                ctx.stroke(curve { BrushPreview.pressureResponse(brush, pressure: $0).opacity }, with: .color(.orange), lineWidth: 1.5)
                ctx.stroke(curve { BrushPreview.pressureResponse(brush, pressure: $0).size }, with: .color(.accentColor), lineWidth: 1.5)
            }
            .frame(height: 56)
            HStack(spacing: 8) {
                Label("太さ", systemImage: "circle.fill").foregroundStyle(Color.accentColor)
                Label("不透明度", systemImage: "circle.fill").foregroundStyle(.orange)
                Spacer()
                Text("筆圧 →").foregroundStyle(.secondary)
            }
            .labelStyle(SmallDotLabelStyle())
            .font(.caption2)
        }
    }
}

private struct SmallDotLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 6))
            configuration.title.foregroundStyle(.secondary)
        }
    }
}

/// ブラシ先端の形（角度・扁平率を当てたもの）
struct TipShapeView: View {
    let editor: Editor
    let brush: BrushSettings

    var body: some View {
        Group {
            if let img = editor.tip(brush.tipID).previewImage(size: 40) {
                Image(decorative: img, scale: 1)
                    .renderingMode(.template)
                    .scaleEffect(x: 1, y: CGFloat(brush.roundness))
                    .rotationEffect(.degrees(Double(brush.angle)))
            }
        }
        .frame(width: 44, height: 44)
        .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
        .help("先端の形（角度・扁平率を当てたもの）")
    }
}

struct FillOptionsView: View {
    @Binding var settings: FillSettings
    var showExpand: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("参照", selection: $settings.reference) {
                ForEach(FillReference.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .font(.caption)
            Toggle("隣接ピクセルのみ", isOn: $settings.contiguous).font(.caption)
            LabeledSlider(label: "色の誤差", value: $settings.tolerance, range: 0...1, scale: 100, suffix: "%")
            if showExpand {
                LabeledSlider(label: "領域拡縮",
                              value: Binding(get: { Float(settings.expand) }, set: { settings.expand = Int($0.rounded()) }),
                              range: -10...20, suffix: " px")
                LabeledSlider(label: "隙間閉じ",
                              value: Binding(get: { Float(settings.gapClose) }, set: { settings.gapClose = Int($0.rounded()) }),
                              range: 0...10, suffix: " px")
            }
        }
    }
}

struct TransformOptionsView: View {
    @Bindable var editor: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let f = editor.floating {
                let _ = editor.revision
                let p = f.params
                Group {
                    Text(LFormat("位置: %.0f, %.0f", p.tx, p.ty))
                    Text(LFormat("拡大率: %.1f%% × %.1f%%", p.sx * 100, p.sy * 100))
                    Text(LFormat("回転: %.1f°", p.rotation * 180 / .pi))
                }
                .font(.caption.monospacedDigit())
                if f.layerIDs.count > 1 {
                    Text(L("\(f.layerIDs.count) 枚のレイヤーをまとめて変形中"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("左右反転") {
                        var q = p; q.sx = -q.sx; editor.updateTransform(q)
                    }
                    Button("上下反転") {
                        var q = p; q.sy = -q.sy; editor.updateTransform(q)
                    }
                }
                .controlSize(.small)
                HStack {
                    Button("確定 (Return)") { editor.commitTransform() }
                        .keyboardShortcut(.defaultAction)
                    Button("キャンセル (Esc)") { editor.cancelTransform() }
                }
            } else {
                Text(editor.tool == .move ? L("ドラッグでレイヤー（選択範囲）を移動") : L("キャンバスをクリックで変形開始"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("ハンドル: 拡大縮小（Shift で縦横比固定）\n枠の外: 回転（Shift で 15° 単位）\n枠の内側: 移動")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
