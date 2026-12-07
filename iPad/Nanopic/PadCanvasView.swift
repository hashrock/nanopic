import MetalKit
import NanopicCore
import NanopicUI
import SwiftUI
import UIKit

/// iPad のキャンバス。Metal で表示し、Apple Pencil で描き、指で表示を動かす。
/// - Apple Pencil: 描く（筆圧つき）。ダブルタップでブラシと消しゴムを切り替え
/// - 指 1 本: 表示の移動（「指で描く」がオンなら描く）
/// - 指 2 本: 移動・拡大縮小・回転。2 本指タップで取り消し、3 本指タップでやり直し
final class PadCanvasView: UIView, CanvasRenderHost, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    let state: PadState
    var editor: Editor { state.editor }
    private let mtkView = MTKView()
    private var renderer: MetalRenderer?
    private let cursor = BrushCursorView()
    private let perf = PadPerfMonitor()
    private let overlay = SelectionOverlayView()
    private let prediction = CAShapeLayer()
    /// 投げなわの途中の点（キャンバス座標）
    private(set) var lassoPoints: [CGPoint] = []
    /// 矩形・楕円選択の途中の形（キャンバス座標）
    private(set) var shapePreview: (rect: CGRect, ellipse: Bool)?

    private enum Drag {
        case selectShape(start: CGPoint, ellipse: Bool, op: SelectionOp)
        case lasso(op: SelectionOp)
        case lassoFill(erase: Bool)
        case move(startCanvas: CGPoint, startParams: TransformParams)
        case transform(handle: TransformHandle, startCanvas: CGPoint, startParams: TransformParams)
        /// オブジェクト選択で文字レイヤーを動かしている
        case object(start: CGPoint)
    }

    private var drag: Drag?
    private let perfLabel = UILabel()

    // 表示変換: view = T(offset) · R(rotation) · S(zoom) · canvas
    private(set) var zoom: CGFloat = 1
    private(set) var rotation: CGFloat = 0
    private var offset = CGPoint(x: 40, y: 40)
    let backgroundGray: Double = 0.32
    var isPlaybackActive: Bool { false }
    var displayScale: CGFloat { window?.screen.scale ?? traitCollection.displayScale }

    var canvasToView: CGAffineTransform {
        CGAffineTransform(translationX: offset.x, y: offset.y).rotated(by: rotation).scaledBy(x: zoom, y: zoom)
    }

    var viewToCanvas: CGAffineTransform { canvasToView.inverted() }

    private var didInitialFit = false

    // 入力
    private enum Action {
        case stroke
        case eyedropper
        case drag
    }

    /// 描いている（またはスポイトしている）タッチ
    private var activeTouch: UITouch?
    private var action: Action?
    /// 指で描くとき、2 本目の指が来たら取り消せるよう、描き始めを少し待つ
    private var pendingFinger: (touch: UITouch, inputs: [StrokeInput], start: CGPoint, time: TimeInterval)?
    /// 指で描き始めたストローク（ジェスチャーに変わったら取り消す）
    private var fingerStroke = false

    private let pan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let rotate = UIRotationGestureRecognizer()
    private let twoFingerTap = UITapGestureRecognizer()
    private let threeFingerTap = UITapGestureRecognizer()
    private let hover = UIHoverGestureRecognizer()
    /// 文字ツール: 指でタップした所に入力欄を出す（Apple Pencil は touchesBegan から）
    private let textTap = UITapGestureRecognizer()

    /// 文字の入力欄と、その上に出す設定・確定のバー
    private var textEntry: PadTextEntry?
    private var textFontButton: UIButton?
    private var textSizeLabel: UILabel?
    private var textVerticalButton: UIButton?

    init(state: PadState) {
        self.state = state
        super.init(frame: .zero)
        backgroundColor = UIColor(white: backgroundGray, alpha: 1)
        clipsToBounds = true
        isMultipleTouchEnabled = true

        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.framebufferOnly = true
        mtkView.isUserInteractionEnabled = false
        renderer = MetalRenderer(view: mtkView)
        renderer?.canvas = self
        mtkView.delegate = renderer
        addSubview(mtkView)

        overlay.canvas = self
        addSubview(overlay)
        prediction.fillColor = nil
        prediction.lineCap = .round
        prediction.lineJoin = .round
        layer.insertSublayer(prediction, above: mtkView.layer)

        cursor.isUserInteractionEnabled = false
        cursor.isHidden = true
        addSubview(cursor)

        perfLabel.numberOfLines = 0
        perfLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        perfLabel.textColor = .white
        perfLabel.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        perfLabel.isUserInteractionEnabled = false
        addSubview(perfLabel)
        perf.onSummary = { [weak self] text in
            guard let self else { return }
            perfLabel.text = text
            layoutPerfLabel()
        }

        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        for g in [pan, pinch, rotate] as [UIGestureRecognizer] {
            g.allowedTouchTypes = direct
            g.delegate = self
            addGestureRecognizer(g)
        }
        pan.addTarget(self, action: #selector(handlePan(_:)))
        pinch.addTarget(self, action: #selector(handlePinch(_:)))
        rotate.addTarget(self, action: #selector(handleRotate(_:)))
        pan.maximumNumberOfTouches = 2

        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = direct
        twoFingerTap.addTarget(self, action: #selector(handleUndoTap))
        addGestureRecognizer(twoFingerTap)
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.allowedTouchTypes = direct
        threeFingerTap.addTarget(self, action: #selector(handleRedoTap))
        addGestureRecognizer(threeFingerTap)
        twoFingerTap.require(toFail: threeFingerTap)

        twoFingerTap.delegate = self
        threeFingerTap.delegate = self
        textTap.delegate = self
        textTap.allowedTouchTypes = direct
        textTap.cancelsTouchesInView = false
        textTap.addTarget(self, action: #selector(handleTextTap(_:)))
        addGestureRecognizer(textTap)
        observeTool()

        // Apple Pencil を近づけたとき（ホバー）にブラシの大きさを見せる
        hover.addTarget(self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)

        editor.onNeedsDisplay = { [weak self] in self?.requestDisplay() }
        state.canvas = self
        updateGestureConfiguration()
        updatePerfConfiguration()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        mtkView.frame = bounds
        overlay.frame = bounds
        prediction.frame = bounds
        layoutPerfLabel()
        if !didInitialFit && bounds.width > 10 {
            didInitialFit = true
            fitToView()
        } else {
            requestDisplay()
        }
    }

    func updateGestureConfiguration() {
        // 指で描くときは、移動は 2 本指だけ
        pan.minimumNumberOfTouches = state.fingerDrawing ? 2 : 1
    }

    func updatePerfConfiguration() {
        perfLabel.isHidden = !state.perfEnabled
        renderer?.onTiming = state.perfEnabled ? { [weak self] in self?.perf.frame($0) } : nil
        if state.perfEnabled, perfLabel.text == nil { perfLabel.text = "ペンで描くと計測します" } // l10n:skip 性能の計測（開発用）は訳さない
        if !state.perfEnabled { perf.cancel() }
        layoutPerfLabel()
    }

    private func layoutPerfLabel() {
        let size = perfLabel.sizeThatFits(CGSize(width: 340, height: CGFloat.greatestFiniteMagnitude))
        perfLabel.frame = CGRect(origin: CGPoint(x: 12, y: 72), size: size)
    }

    private func feedStroke(_ touches: [UITouch]) {
        let t0 = CACurrentMediaTime()
        for c in touches {
            if state.perfEnabled { perf.record(c, in: self) }
            editor.continueStroke(input(c))
        }
        if state.perfEnabled { perf.handler(ms: (CACurrentMediaTime() - t0) * 1000) }
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        guard state.perfEnabled else { return }
        for t in touches { perf.estimatedUpdate(t) }
    }

    func requestDisplay() {
        mtkView.setNeedsDisplay()
        // 描いている間は全面を描き直さない（重くなるので）
        if action != .stroke { overlay.refresh() }
        if textEntry != nil { updateTextAppearance() }
    }

    // MARK: - 表示変換

    /// 表示の位置（タブを切り替えるときに書類ごとに覚えて戻す）
    var viewport: PadViewport {
        get { PadViewport(zoom: zoom, rotation: rotation, offset: offset) }
        set {
            zoom = newValue.zoom
            rotation = newValue.rotation
            offset = newValue.offset
            viewChanged()
        }
    }

    /// 描いている途中・選択の途中の操作を、確定せずにやめる（タブを切り替えるとき）
    func cancelInteraction() {
        finishText(commit: true)
        pendingFinger = nil
        if action == .stroke { editor.endStroke() }
        drag = nil
        lassoPoints = []
        shapePreview = nil
        clearPrediction()
        activeTouch = nil
        action = nil
        fingerStroke = false
        cursor.isHidden = true
        overlay.refresh()
    }

    func fitToView() {
        let doc = editor.doc
        guard bounds.width > 0, bounds.height > 0 else { return }
        let z = min(bounds.width / CGFloat(doc.width), bounds.height / CGFloat(doc.height)) * 0.9
        rotation = 0
        zoom = min(max(z, 0.01), 64)
        offset = CGPoint(x: (bounds.width - CGFloat(doc.width) * zoom) / 2, y: (bounds.height - CGFloat(doc.height) * zoom) / 2)
        viewChanged()
    }

    func setActualSize() {
        zoom(to: 1, around: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    func zoom(to z: CGFloat, around viewPoint: CGPoint) {
        let c = viewPoint.applying(viewToCanvas)
        zoom = min(max(z, 0.01), 64)
        let t = CGAffineTransform(rotationAngle: rotation).scaledBy(x: zoom, y: zoom)
        let m = c.applying(t)
        offset = CGPoint(x: viewPoint.x - m.x, y: viewPoint.y - m.y)
        viewChanged()
    }

    func rotate(by delta: CGFloat, around viewPoint: CGPoint) {
        let c = viewPoint.applying(viewToCanvas)
        rotation += delta
        let t = CGAffineTransform(rotationAngle: rotation).scaledBy(x: zoom, y: zoom)
        let m = c.applying(t)
        offset = CGPoint(x: viewPoint.x - m.x, y: viewPoint.y - m.y)
        viewChanged()
    }

    func resetRotation() {
        rotate(by: -rotation, around: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    private func viewChanged() {
        state.zoom = Double(zoom)
        state.rotationDegrees = Double(rotation * 180 / .pi)
        requestDisplay()
        overlay.refresh()
    }

    // MARK: - タッチ（描く）

    private func input(_ t: UITouch) -> StrokeInput {
        let p = t.preciseLocation(in: self).applying(viewToCanvas)
        let pressure: Double
        if t.type == .pencil, t.maximumPossibleForce > 0 {
            pressure = StrokeInput.applePencilPressure(force: Double(t.force), maximum: Double(t.maximumPossibleForce))
        } else {
            pressure = 1
        }
        return StrokeInput(x: Double(p.x), y: Double(p.y), pressure: pressure, time: t.timestamp)
    }

    private func directTouchCount(_ event: UIEvent?) -> Int {
        event?.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }.count ?? 0
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if t.type == .pencil {
                // ペンが来たら、指で描きかけていたものは捨てる
                pendingFinger = nil
                if activeTouch == nil || activeTouch?.type != .pencil {
                    if fingerStroke { cancelFingerStroke() }
                    begin(t, event: event)
                }
            } else if t.type == .direct, state.fingerDrawing, activeTouch == nil {
                if directTouchCount(event) == 1 {
                    pendingFinger = (t, [input(t)], t.location(in: self), t.timestamp)
                } else {
                    pendingFinger = nil
                }
            }
        }
        if let p = pendingFinger, directTouchCount(event) > 1 || !touches.contains(p.touch) && touches.contains(where: { $0.type == .direct }) {
            pendingFinger = nil
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = pendingFinger, touches.contains(p.touch) {
            let loc = p.touch.location(in: self)
            var inputs = p.inputs
            for c in event?.coalescedTouches(for: p.touch) ?? [p.touch] { inputs.append(input(c)) }
            pendingFinger?.inputs = inputs
            // 少し動くか少し待ってから描き始める（2 本指の操作と区別する）
            if hypot(loc.x - p.start.x, loc.y - p.start.y) > 8 || p.touch.timestamp - p.time > 0.12 {
                pendingFinger = nil
                if directTouchCount(event) == 1 {
                    startFingerStroke(p.touch, inputs: inputs)
                }
            }
            return
        }
        guard let t = activeTouch, touches.contains(t) else { return }
        switch action {
        case .stroke:
            feedStroke(event?.coalescedTouches(for: t) ?? [t])
            updateCursor(at: t.location(in: self), visible: t.type == .pencil)
            updatePrediction(event?.predictedTouches(for: t) ?? [])
        case .eyedropper:
            pick(t.location(in: self))
        case .drag:
            for c in event?.coalescedTouches(for: t) ?? [t] { updateDrag(c.preciseLocation(in: self)) }
        case nil:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = pendingFinger, touches.contains(p.touch) {
            // 指で軽く触っただけ: 点を描く（塗りつぶし・スポイトはその場所で）
            pendingFinger = nil
            if directTouchCount(event) == 0 {
                startFingerStroke(p.touch, inputs: p.inputs)
                end()
            }
            return
        }
        guard let t = activeTouch, touches.contains(t) else { return }
        if action == .stroke {
            feedStroke(event?.coalescedTouches(for: t) ?? [])
        }
        end()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = pendingFinger, touches.contains(p.touch) { pendingFinger = nil }
        guard let t = activeTouch, touches.contains(t) else { return }
        if action == .drag {
            cancelDrag()
        } else if fingerStroke {
            // 指のストロークがジェスチャーに変わった: なかったことにする
            cancelFingerStroke()
        } else {
            end()
        }
    }

    private func startFingerStroke(_ t: UITouch, inputs: [StrokeInput]) {
        guard let first = inputs.first else { return }
        if begin(t, event: nil, firstInput: first) {
            fingerStroke = action == .stroke
            if action == .stroke {
                for i in inputs.dropFirst() { editor.continueStroke(i) }
            }
        }
    }

    /// タッチでツールを使い始める。ストロークを始めたら true
    @discardableResult
    private func begin(_ t: UITouch, event: UIEvent?, firstInput: StrokeInput? = nil) -> Bool {
        let vp = t.location(in: self)
        let cp = vp.applying(viewToCanvas)
        switch editor.tool {
        case .brush, .eraser:
            let i = firstInput ?? input(t)
            let beginStart = CACurrentMediaTime()
            if editor.beginStroke(i, usePressure: t.type == .pencil, zoom: Double(zoom)) {
                if state.perfEnabled {
                    let b = editor.currentBrush
                    let doc = editor.doc
                    let meta = String(format: "%dx%d 層%d %.0fpx 手ブレ%.0f 倍率%.2f", doc.width, doc.height, doc.layers.count, // l10n:skip
                                      Double(b.size), Double(b.smoothing) * 100, Double(zoom))
                    perf.begin(meta: meta, beginMs: (CACurrentMediaTime() - beginStart) * 1000)
                    perf.record(t, in: self)
                }
                activeTouch = t
                action = .stroke
                updateCursor(at: vp, visible: t.type == .pencil)
                return true
            } else {
                refuse(lockedMessage)
            }
        case .fill:
            if editor.canPaintOnActiveLayer {
                editor.fill(atX: Int(floor(cp.x)), y: Int(floor(cp.y)))
            } else {
                state.show(lockedMessage)
            }
        case .lassoFill, .lassoErase:
            editor.commitTransform()
            guard editor.canPaintOnActiveLayer else {
                refuse(lockedMessage)
                return false
            }
            lassoPoints = [cp]
            startDrag(.lassoFill(erase: editor.tool == .lassoErase), t)
        case .lasso:
            editor.commitTransform()
            lassoPoints = [cp]
            startDrag(.lasso(op: state.selectionOp), t)
        case .selectRect, .selectEllipse:
            editor.commitTransform()
            startDrag(.selectShape(start: cp, ellipse: editor.tool == .selectEllipse, op: state.selectionOp), t)
        case .wand:
            editor.wandSelect(atX: Int(floor(cp.x)), y: Int(floor(cp.y)), op: state.selectionOp)
            overlay.refresh()
        case .move:
            if editor.floating != nil || editor.beginTransform(), let f = editor.floating {
                editor.recordTransformStep()
                startDrag(.move(startCanvas: cp, startParams: f.params), t)
            } else {
                refuse(L("動かせるものがありません"))
            }
        case .transform:
            if editor.floating != nil || editor.beginTransform(), let f = editor.floating {
                editor.recordTransformStep()
                let handle = f.hitHandle(vp, transform: canvasToView, radius: 24)
                startDrag(.transform(handle: handle, startCanvas: cp, startParams: f.params), t)
            } else {
                refuse(L("変形できるものがありません"))
            }
        case .eyedropper:
            activeTouch = t
            action = .eyedropper
            pick(vp)
        case .text:
            textTapped(at: cp)
        case .object:
            // 文字レイヤーを選んでドラッグで動かす。2 回タップで文字を直す
            guard let id = editor.textLayer(at: cp) else {
                if textEntry != nil { finishText(commit: true) }
                return false
            }
            if t.tapCount >= 2 {
                textTapped(at: cp)
            } else {
                if textEntry != nil { finishText(commit: true) }
                editor.setActiveLayer(id)
                if editor.beginObjectMove(id) { startDrag(.object(start: cp), t) }
            }
        default:
            break
        }
        return false
    }

    private var lockedMessage: String {
        guard let l = editor.doc.activeLayer else { return L("描けるレイヤーがありません") }
        if l.isFolder { return L("フォルダーには描けません") }
        if l.locked { return L("レイヤーがロックされています") }
        if !l.visible { return L("非表示のレイヤーには描けません") }
        return L("このレイヤーには描けません")
    }

    private func end() {
        if action == .drag { finishDrag() }
        clearPrediction()
        if action == .stroke {
            let t0 = CACurrentMediaTime()
            editor.endStroke()
            if state.perfEnabled { perf.end(endMs: (CACurrentMediaTime() - t0) * 1000, dabs: editor.strokeDabCount) }
        }
        activeTouch = nil
        action = nil
        fingerStroke = false
        cursor.isHidden = true
    }

    private func cancelFingerStroke() {
        perf.cancel()
        clearPrediction()
        if action == .stroke {
            editor.endStroke()
            editor.undo()
        }
        activeTouch = nil
        action = nil
        fingerStroke = false
    }

    private func refuse(_ message: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        state.show(message)
    }

    // MARK: - 予測の仮表示

    /// 実際に描き終わるまでの線の先を、仮の線で見せる（次のイベントで置き換わる）
    private func updatePrediction(_ touches: [UITouch]) {
        guard let p = editor.strokePreview(predicted: touches.map(input)) else {
            clearPrediction()
            return
        }
        let path = CGMutablePath()
        path.addLines(between: p.points.map { $0.applying(canvasToView) })
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        prediction.path = path
        prediction.lineWidth = CGFloat(p.radius * 2) * zoom
        prediction.strokeColor = UIColor(red: CGFloat(p.color.x), green: CGFloat(p.color.y), blue: CGFloat(p.color.z), alpha: CGFloat(p.alpha)).cgColor
        CATransaction.commit()
    }

    private func clearPrediction() {
        guard prediction.path != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        prediction.path = nil
        CATransaction.commit()
    }

    // MARK: - 選択・移動・変形

    private func startDrag(_ d: Drag, _ t: UITouch) {
        drag = d
        activeTouch = t
        action = .drag
        overlay.refresh()
    }

    private func updateDrag(_ vp: CGPoint) {
        let cp = vp.applying(viewToCanvas)
        switch drag {
        case let .selectShape(start, ellipse, _):
            shapePreview = (CGRect(x: min(start.x, cp.x), y: min(start.y, cp.y), width: abs(cp.x - start.x), height: abs(cp.y - start.y)), ellipse)
        case .lasso, .lassoFill:
            if let last = lassoPoints.last, hypot(last.x - cp.x, last.y - cp.y) * zoom > 1.5 {
                lassoPoints.append(cp)
            }
        case let .object(start):
            editor.moveObject(by: CGPoint(x: cp.x - start.x, y: cp.y - start.y))
        case let .move(startCanvas, startParams):
            // 移動は整数ピクセル単位（再サンプリングでぼけないように）
            var p = startParams
            p.tx = (startParams.tx + Double(cp.x - startCanvas.x)).rounded()
            p.ty = (startParams.ty + Double(cp.y - startCanvas.y)).rounded()
            editor.updateTransform(p)
        case let .transform(handle, startCanvas, startParams):
            if let f = editor.floating {
                editor.updateTransform(f.draggedParams(handle: handle, startCanvas: startCanvas, startParams: startParams, current: cp, constrain: false))
            }
        case nil:
            break
        }
        overlay.refresh()
        requestDisplay()
    }

    private func closedLasso() -> CGPath? {
        guard lassoPoints.count > 2 else { return nil }
        let path = CGMutablePath()
        path.addLines(between: lassoPoints)
        path.closeSubpath()
        return path
    }

    private func finishDrag() {
        switch drag {
        case let .selectShape(_, ellipse, op):
            if var r = shapePreview?.rect, r.width * zoom > 2 || r.height * zoom > 2 {
                if !ellipse {
                    // 矩形選択はピクセル境界に揃える
                    r = CGRect(x: r.minX.rounded(), y: r.minY.rounded(),
                               width: r.maxX.rounded() - r.minX.rounded(), height: r.maxY.rounded() - r.minY.rounded())
                }
                editor.select(path: ellipse ? CGPath(ellipseIn: r, transform: nil) : CGPath(rect: r, transform: nil), op: op)
            } else if op == .replace {
                editor.deselect()
            }
        case let .lasso(op):
            if let path = closedLasso() {
                editor.select(path: path, op: op)
            } else if op == .replace {
                editor.deselect()
            }
        case let .lassoFill(erase):
            if let path = closedLasso() { editor.lassoFill(path: path, erase: erase) }
        case .object:
            editor.endObjectMove()
        default:
            break
        }
        clearDrag()
    }

    /// 途中で別の操作に変わった: 投げなわなどは確定しない
    private func cancelDrag() {
        clearDrag()
        activeTouch = nil
        action = nil
    }

    private func clearDrag() {
        editor.endObjectMove()
        drag = nil
        lassoPoints = []
        shapePreview = nil
        overlay.refresh()
        requestDisplay()
    }

    private func pick(_ vp: CGPoint) {
        let cp = vp.applying(viewToCanvas)
        if let c = editor.pickColor(x: Int(floor(cp.x)), y: Int(floor(cp.y))) {
            editor.mainColor = c
        }
    }

    // MARK: - ジェスチャー（表示）

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let nav: [UIGestureRecognizer] = [pan, pinch, rotate]
        return nav.contains(g) && nav.contains(other)
    }

    /// 文字の入力欄・縦書きのパネル・バーの上の指は、キャンバスの操作（表示の移動・確定のタップなど）に渡さない。
    /// 渡すと、バーのボタンが指では押せなくなる（Apple Pencil はこれらの操作の対象外なので押せていた）
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let e = textEntry, let v = touch.view else { return true }
        return !(v.isDescendant(of: e.bar) || v.isDescendant(of: e.dialog) || v.isDescendant(of: e.field))
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        // Apple Pencil で描いている間も指で表示は動かせる。指で描いている途中に 2 本目が来たら表示の操作に切り替える
        return true
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        offset.x += d.x
        offset.y += d.y
        g.setTranslation(.zero, in: self)
        viewChanged()
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard g.numberOfTouches >= 2 else { return }
        zoom(to: zoom * g.scale, around: g.location(in: self))
        g.scale = 1
    }

    @objc private func handleRotate(_ g: UIRotationGestureRecognizer) {
        guard g.numberOfTouches >= 2 else { return }
        rotate(by: g.rotation, around: g.location(in: self))
        g.rotation = 0
        if g.state == .ended {
            // 0° 付近で離したらまっすぐに戻す
            let deg = rotation * 180 / .pi
            let r = deg.truncatingRemainder(dividingBy: 360)
            if abs(r) < 4 || abs(abs(r) - 360) < 4 { resetRotation() }
        }
    }

    @objc private func handleUndoTap() {
        guard activeTouch == nil || fingerStroke else { return }
        if fingerStroke { cancelFingerStroke() }
        if editor.undoLabel != nil {
            let label = editor.undoLabel ?? ""
            editor.undo()
            state.show(L("取り消し: \(label)"))
        }
    }

    @objc private func handleRedoTap() {
        guard activeTouch == nil else { return }
        if let label = editor.redoLabel {
            editor.redo()
            state.show(L("やり直し: \(label)"))
        }
    }

    // MARK: - Apple Pencil

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            updateCursor(at: g.location(in: self), visible: true)
        default:
            if activeTouch == nil { cursor.isHidden = true }
        }
    }

    private func updateCursor(at vp: CGPoint, visible: Bool) {
        guard visible, [.brush, .eraser].contains(editor.tool) else {
            cursor.isHidden = true
            return
        }
        let d = max(4, CGFloat(editor.currentBrush.size) * zoom)
        cursor.bounds = CGRect(x: 0, y: 0, width: d + 2, height: d + 2)
        cursor.center = vp
        cursor.isHidden = false
        cursor.setNeedsDisplay()
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        handlePencilTap(UIPencilInteraction.preferredTapAction)
    }

    private var toolBeforeEraser: Tool = .brush

    private func handlePencilTap(_ action: UIPencilPreferredAction) {
        switch action {
        case .ignore:
            return
        case .showColorPalette:
            state.showColorPanelRequest += 1
        default:
            // ブラシ ⇄ 消しゴム（直前のツールに戻す設定でも同じ動き）
            if editor.tool == .eraser {
                editor.selectTool(toolBeforeEraser == .eraser ? .brush : toolBeforeEraser)
            } else {
                toolBeforeEraser = editor.tool
                editor.selectTool(.eraser)
            }
        }
    }
}

/// ブラシの大きさを示す円
final class BrushCursorView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let r = bounds.insetBy(dx: 1, dy: 1)
        ctx.setLineWidth(1)
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.6).cgColor)
        ctx.strokeEllipse(in: r)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.8).cgColor)
        ctx.strokeEllipse(in: r.insetBy(dx: 1, dy: 1))
    }
}

/// SwiftUI に載せるためのラッパー
struct CanvasRepresentable: UIViewRepresentable {
    let state: PadState

    func makeUIView(context: Context) -> PadCanvasView {
        PadCanvasView(state: state)
    }

    func updateUIView(_ view: PadCanvasView, context: Context) {}
}

// MARK: - 文字ツール

/// 入力中の文字（Mac の TextEntryController と同じ考え方）。直している文字レイヤーがあれば editingID
final class PadTextEntry {
    let field: PadTextField
    let bar: UIView
    /// 基準点（キャンバス座標）。横書きは 1 行目の左上、縦書きは 1 列目の右上
    let origin: CGPoint
    let editingID: UUID?
    let original: TextContent?
    let colorAtBegin: SIMD3<Float>
    /// 縦書きの見本（キャンバスに重ねる）
    let preview = CALayer()
    /// 縦書きの入力パネル（入力欄はここへ移る）
    let dialog = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    let dialogTitle = UILabel()
    var layingOut = false

    init(field: PadTextField, bar: UIView, origin: CGPoint, editingID: UUID?, original: TextContent?, colorAtBegin: SIMD3<Float>) {
        self.field = field
        self.bar = bar
        self.origin = origin
        self.editingID = editingID
        self.original = original
        self.colorAtBegin = colorAtBegin
    }

    func content(_ editor: Editor) -> TextContent {
        var color = editor.mainColor
        if let o = original, editor.mainColor == colorAtBegin { color = o.color }
        return TextContent(string: field.text ?? "", settings: editor.textSettings, color: color, origin: origin)
    }
}

/// 文字の入力欄。Return で改行。ハードウェアキーボードでは ⌘Return で確定、Esc で取り消す
final class PadTextField: UITextView {
    var onEscape: (() -> Void)?
    var onCommit: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))
        esc.wantsPriorityOverSystemBehavior = true
        let commit = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(commit))
        commit.wantsPriorityOverSystemBehavior = true
        return [esc, commit]
    }

    @objc private func escape() { onEscape?() }
    @objc private func commit() { onCommit?() }
}

extension PadCanvasView: UITextViewDelegate {
    /// ツールを替えたら入力中の文字を確定する
    fileprivate func observeTool() {
        withObservationTracking {
            _ = state.editor.tool
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.editor.tool != .text && self.editor.tool != .object { self.finishText(commit: true) }
                self.observeTool()
            }
        }
    }

    @objc fileprivate func handleTextTap(_ g: UITapGestureRecognizer) {
        // 指で描く設定のときは、指のタッチも touchesBegan から来る
        guard g.state == .ended, editor.tool == .text, !state.fingerDrawing else { return }
        textTapped(at: g.location(in: self).applying(viewToCanvas))
    }

    /// 入力中なら確定するだけ。そうでなければその場所に入力欄を出す
    fileprivate func textTapped(at cp: CGPoint) {
        if textEntry != nil {
            finishText(commit: true)
            return
        }
        var origin = cp
        var editingID: UUID?
        var original: TextContent?
        // 文字レイヤーを押したら、その中身を直す
        if let id = editor.textLayer(at: cp), let content = editor.doc.node(id)?.text {
            editingID = id
            original = content
            origin = content.origin
            editor.textSettings = content.settings
            editor.setActiveLayer(id)
            editor.hiddenTextLayerID = id
        }
        // 大きさを layoutManager で測るので TextKit 1 にする
        let field = PadTextField(usingTextLayoutManager: false)
        field.text = original?.string ?? ""
        field.backgroundColor = .clear
        field.isScrollEnabled = false
        field.textContainerInset = .zero
        field.textContainer.lineFragmentPadding = 0
        field.textContainer.widthTracksTextView = false
        field.textContainer.heightTracksTextView = false
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.autocapitalizationType = .none
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.delegate = self
        field.layer.borderWidth = 1
        field.layer.borderColor = tintColor.withAlphaComponent(0.7).cgColor
        field.layer.anchorPoint = .zero
        field.onEscape = { [weak self] in self?.finishText(commit: false) }
        field.onCommit = { [weak self] in self?.finishText(commit: true) }
        let bar = makeTextBar()
        let entry = PadTextEntry(field: field, bar: bar, origin: origin, editingID: editingID, original: original, colorAtBegin: editor.mainColor)
        entry.dialog.layer.cornerRadius = 14
        entry.dialog.clipsToBounds = true
        entry.dialog.isHidden = true
        entry.dialogTitle.text = L("縦書き")
        entry.dialogTitle.font = .preferredFont(forTextStyle: .headline)
        entry.dialog.contentView.addSubview(entry.dialogTitle)
        addSubview(entry.dialog)
        addSubview(field)
        addSubview(bar)
        entry.preview.anchorPoint = .zero
        entry.preview.magnificationFilter = .nearest
        layer.addSublayer(entry.preview)
        textEntry = entry
        updateTextAppearance()
        field.becomeFirstResponder()
    }

    /// 入力を終える。commit なら編集レイヤーに描く
    func finishText(commit: Bool) {
        guard let e = textEntry else { return }
        textEntry = nil
        textFontButton = nil
        textSizeLabel = nil
        textVerticalButton = nil
        // 変換中の文字は、そのまま確定してから読む
        if e.field.markedTextRange != nil { e.field.unmarkText() }
        let content = e.content(editor)
        e.field.delegate = nil
        e.field.resignFirstResponder()
        e.field.removeFromSuperview()
        e.bar.removeFromSuperview()
        e.dialog.removeFromSuperview()
        e.preview.removeFromSuperlayer()
        editor.hiddenTextLayerID = nil
        if commit {
            let empty = content.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if let id = e.editingID {
                if empty { editor.deleteTextLayer(id) } else { editor.setText(content, layerID: id) }
            } else if !empty {
                editor.addTextLayer(content)
            }
        }
        state.savePreferences()
    }

    func textViewDidChange(_ textView: UITextView) { updateTextAppearance() }

    /// 変換中の文字が変わったときも大きさを合わせる
    func textViewDidChangeSelection(_ textView: UITextView) { updateTextAppearance() }

    /// 表示の倍率・回転・描画色・設定に合わせて、入力欄とバーを置き直す
    fileprivate func updateTextAppearance() {
        // 入力欄を動かすと、選択が変わった知らせでまたここに来る
        guard let e = textEntry, !e.layingOut else { return }
        e.layingOut = true
        defer { e.layingOut = false }
        let settings = editor.textSettings
        let content = e.content(editor)
        let anchor = settings.vertical ? layoutVerticalEntry(e, content) : layoutHorizontalEntry(e, content)
        textVerticalButton?.configuration?.baseForegroundColor = settings.vertical ? tintColor : .label
        textVerticalButton?.isSelected = settings.vertical
        // バーは入力欄（縦書きはパネル）の上（入らなければ下）に
        let bar = e.bar
        textFontButton?.setTitle(settings.fontFamily.isEmpty ? L("システム") : settings.fontFamily, for: .normal)
        textSizeLabel?.text = String(format: "%.0f px", settings.size)
        let size = bar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        var y = anchor.minY - size.height - 8
        if y < safeAreaInsets.top + 4 { y = anchor.maxY + 8 }
        let x = min(max(anchor.minX, 8), max(8, bounds.width - size.width - 8))
        bar.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 入力欄を container の中へ移す（移すと入力が外れるので、入力中なら戻す）
    private func move(_ field: PadTextField, into container: UIView) {
        guard field.superview !== container else { return }
        let focused = field.isFirstResponder
        field.removeFromSuperview()
        container.addSubview(field)
        if focused { field.becomeFirstResponder() }
    }

    /// 文字の属性を入力欄にそろえる。変換中は触らない（UIKit では変換が切れたり、変換中の文字が出なくなったりする）。
    /// 変換中の文字は typingAttributes で入り、確定したあとの呼び出しでそろえる
    private func applyAttributes(_ attrs: [NSAttributedString.Key: Any], to field: PadTextField) {
        guard field.markedTextRange == nil else { return }
        field.typingAttributes = attrs
        let storage = field.textStorage
        if storage.length > 0 {
            storage.beginEditing()
            storage.addAttributes(attrs, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
    }

    /// 横書き: キャンバスの上に、描く文字と同じ大きさ・色・字間・行間の入力欄を直に置く。入力欄の枠を返す
    private func layoutHorizontalEntry(_ e: PadTextEntry, _ content: TextContent) -> CGRect {
        let settings = editor.textSettings
        let field = e.field
        e.dialog.isHidden = true
        e.preview.isHidden = true
        move(field, into: self)
        field.isScrollEnabled = false
        field.textContainerInset = .zero
        field.textContainer.widthTracksTextView = false
        field.backgroundColor = .clear
        field.layer.borderWidth = 1
        field.layer.cornerRadius = 0
        let ct = CTFontCreateCopyWithAttributes(settings.font, CTFontGetSize(settings.font) * max(zoom, 0.01), nil, nil)
        let font = ct as UIFont
        let c = content.color
        let color = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        // 行間は行の下に足す。詰めるときは行の高さを決める
        let natural = TextRasterizer.lineHeight(ct)
        let para = NSMutableParagraphStyle()
        let spacing = CGFloat(min(max(settings.lineSpacing, TextSettings.lineSpacingRange.lowerBound), TextSettings.lineSpacingRange.upperBound))
        if spacing >= 1 {
            para.lineSpacing = natural * (spacing - 1)
        } else {
            para.minimumLineHeight = natural * spacing
            para.maximumLineHeight = natural * spacing
        }
        applyAttributes([.font: font, .foregroundColor: color, .paragraphStyle: para, .kern: settings.kern * zoom], to: field)
        field.tintColor = color
        // 折り返さない大きさを測る。枠を大きくするのは測る間だけ（UITextView は枠の大きさの面に描くので、
        // 大きいままだと描けず、入力欄を離れるまで文字が出ない）
        let container = field.textContainer
        container.size = CGSize(width: 1e6, height: 1e6)
        field.layoutManager.ensureLayout(for: container)
        let used = field.layoutManager.usedRect(for: container)
        // 次の文字とカーソルが見えるよう、文字の進む向きに少し余白をとる
        let width = ceil(used.width) + max(12, font.pointSize * 0.5)
        let height = max(ceil(used.height), ceil(natural))
        container.size = CGSize(width: width, height: height)
        // 入力欄の左上を文字の左上（描く位置）に合わせ、キャンバスの回転にも合わせる（anchorPoint は左上）
        field.transform = .identity
        field.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        field.center = e.origin.applying(canvasToView)
        field.transform = CGAffineTransform(rotationAngle: rotation)
        return field.frame
    }

    /// 縦書き: UITextView は縦に組めないので、入力はふつうの横書きの小さなパネルでし、
    /// キャンバスには縦に組んだ見本を重ねる。パネルの枠を返す
    private func layoutVerticalEntry(_ e: PadTextEntry, _ content: TextContent) -> CGRect {
        let settings = editor.textSettings
        let field = e.field
        let dialog = e.dialog
        dialog.isHidden = false
        move(field, into: dialog.contentView)
        field.transform = .identity
        field.isScrollEnabled = true
        field.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        field.textContainer.widthTracksTextView = true
        field.backgroundColor = .secondarySystemBackground
        field.layer.borderWidth = 0
        field.layer.cornerRadius = 8
        field.tintColor = tintColor
        let font = CTFontCreateCopyWithAttributes(settings.font, 17, nil, nil) as UIFont
        applyAttributes([.font: font, .foregroundColor: UIColor.label, .paragraphStyle: NSParagraphStyle.default], to: field)

        // 見本（変換中の文字も入る）。入力中と分かるよう枠を付ける。まだ空なら 1 文字分の枠だけ
        let zoom = max(self.zoom, 0.01)
        let em = CGFloat(settings.size)
        var r = CGRect(x: e.origin.x - em, y: e.origin.y, width: em, height: em)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        e.preview.contents = nil
        if !field.text.isEmpty, let (img, b) = Editor.textPreviewImage(content) {
            e.preview.contents = img
            r = CGRect(x: b.minX, y: b.minY, width: b.width, height: b.height)
        }
        e.preview.isHidden = false
        e.preview.borderWidth = 1
        e.preview.borderColor = tintColor.withAlphaComponent(0.7).cgColor
        e.preview.setAffineTransform(.identity)
        e.preview.bounds = CGRect(x: 0, y: 0, width: r.width * zoom, height: r.height * zoom)
        e.preview.position = r.origin.applying(canvasToView)
        e.preview.setAffineTransform(CGAffineTransform(rotationAngle: rotation))
        CATransaction.commit()

        // パネルは見本の右に置く。入らなければ左、それも入らなければ端に寄せる。キーボードに隠れないよう上半分に
        let w: CGFloat = 320, fieldH: CGFloat = 110, titleH: CGFloat = 30
        let h = titleH + fieldH + 10
        e.dialogTitle.frame = CGRect(x: 14, y: 4, width: w - 28, height: titleH - 4)
        field.frame = CGRect(x: 10, y: titleH, width: w - 20, height: fieldH)
        let shown = e.preview.frame
        var x = shown.maxX + 16
        if x + w > bounds.width - 8 { x = shown.minX - 16 - w }
        x = min(max(x, 8), max(8, bounds.width - w - 8))
        let top = safeAreaInsets.top + 70
        let y = min(max(shown.minY, top), max(top, bounds.height * 0.5 - h))
        dialog.frame = CGRect(x: x, y: y, width: w, height: h)
        return dialog.frame
    }

    private func makeTextBar() -> UIView {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        blur.layer.cornerRadius = 12
        blur.clipsToBounds = true

        let font = UIButton(configuration: .plain())
        font.showsMenuAsPrimaryAction = true
        font.menu = makeFontMenu()
        font.titleLabel?.lineBreakMode = .byTruncatingTail
        font.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        font.accessibilityLabel = L("フォント")
        textFontButton = font

        let sizeLabel = UILabel()
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        sizeLabel.textAlignment = .center
        sizeLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true
        textSizeLabel = sizeLabel

        func button(_ symbol: String, _ label: String, prominent: Bool = false, _ action: @escaping () -> Void) -> UIButton {
            var config: UIButton.Configuration = prominent ? .borderedProminent() : .plain()
            config.image = UIImage(systemName: symbol)
            let b = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
            b.accessibilityLabel = label
            return b
        }
        let smaller = button("minus", L("文字を小さく")) { [weak self] in self?.stepTextSize(1 / 1.25) }
        let larger = button("plus", L("文字を大きく")) { [weak self] in self?.stepTextSize(1.25) }
        var vconfig = UIButton.Configuration.plain()
        vconfig.title = L("縦書き")
        let vertical = UIButton(configuration: vconfig, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            editor.textSettings.vertical.toggle()
            updateTextAppearance()
        })
        vertical.accessibilityLabel = L("縦書き")
        textVerticalButton = vertical
        let cancel = button("xmark", L("キャンセル")) { [weak self] in self?.finishText(commit: false) }
        let done = button("checkmark", L("確定"), prominent: true) { [weak self] in self?.finishText(commit: true) }

        let stack = UIStackView(arrangedSubviews: [font, smaller, sizeLabel, larger, vertical, cancel, done])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -4),
        ])
        return blur
    }

    private func makeFontMenu() -> UIMenu {
        let current = editor.textSettings.fontFamily
        func item(_ title: String, _ family: String) -> UIAction {
            UIAction(title: title, state: family == current ? .on : .off) { [weak self] _ in
                guard let self else { return }
                editor.textSettings.fontFamily = family
                textFontButton?.menu = makeFontMenu()
                updateTextAppearance()
            }
        }
        let families = TextSettings.availableFamilies().map { item($0, $0) }
        return UIMenu(children: [UIMenu(options: .displayInline, children: [item(L("システム"), "")]),
                                 UIMenu(options: .displayInline, children: families)])
    }

    private func stepTextSize(_ factor: Double) {
        let r = TextSettings.sizeRange
        editor.textSettings.size = min(max((editor.textSettings.size * factor).rounded(), r.lowerBound), r.upperBound)
        updateTextAppearance()
    }
}
