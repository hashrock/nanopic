import NanopicCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - タイムライン（作品のとき）の開け閉め・再生・書き出し

/// 動画の書き出しの進み具合。裏のスレッドから読むのはロックで守った isCancelled だけ
@Observable
final class PadMovieProgress: @unchecked Sendable {
    var done = 0
    var total = 1
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

extension PadState {
    /// タイムラインを出している（作品のときだけ。Mac の「描くモードのタイムライン」と同じ）
    var timelineOpen: Bool { activeDocument.book != nil && showsTimeline }

    func setShowsTimeline(_ on: Bool) {
        showsTimeline = on
        syncTimeline()
    }

    /// 書類・ページを切り替えたあと、今のエディターにタイムラインの開け閉めを合わせる
    func syncTimeline() {
        if !timelineOpen { stopPlayback() }
        guard editor.timelineOpen != timelineOpen else { return }
        editor.timelineOpen = timelineOpen
        if timelineOpen { editor.goToFrame(editor.currentFrame) }
        editor.markAllDirty()
    }

    func togglePlayback() {
        isPlaying ? stopPlayback() : startPlayback()
    }

    func startPlayback() {
        stopPlayback()
        let e = editor
        let t = e.timeline
        if !t.loop && e.currentFrame >= t.frameCount - 1 { e.goToFrame(0) }
        isPlaying = true
        e.beginPlayback()
        playTimer = Timer.scheduledTimer(withTimeInterval: 1 / Double(max(t.fps, 1)), repeats: true) { [weak self] _ in
            // メインスレッドの RunLoop に載せたタイマーなので、メインスレッドで呼ばれる
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = e.timeline
                let next = e.currentFrame + 1
                if next >= t.frameCount {
                    if t.loop { e.goToFrame(0) } else { self.stopPlayback() }
                } else {
                    e.goToFrame(next)
                }
            }
        }
    }

    /// 再生を止め、レイヤーの表示を今のコマに合わせる
    func stopPlayback() {
        playTimer?.invalidate()
        playTimer = nil
        guard isPlaying else { return }
        isPlaying = false
        editor.endPlayback()
    }

    /// 前後のコマへ（再生は止める）
    func stepFrame(_ delta: Int) {
        stopPlayback()
        let t = editor.timeline
        var f = editor.currentFrame + delta
        if t.loop { f = (f % t.frameCount + t.frameCount) % t.frameCount }
        editor.goToFrame(f)
    }

    /// 今のページのタイムラインを動画にする。書けたら一時ファイルの URL を渡す
    func exportMovie(_ format: MovieFormat, completion: @escaping (URL) -> Void) {
        stopPlayback()
        editor.commitTransform()
        let options = editor.movieOptions(format: format)
        let doc = editor.doc
        let values = editor.parameterValues
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("movie-export", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(documentName).appendingPathExtension(format.fileExtension)
        let progress = PadMovieProgress()
        progress.total = doc.timeline.frameCount
        movieExport = progress
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try MovieExport.export(doc, to: url, values: values, options: options) { done, total in
                    DispatchQueue.main.async { progress.done = done; progress.total = total }
                    return !progress.isCancelled
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.movieExport = nil
                switch result {
                case .success: completion(url)
                case .failure(let e) where e is MovieExport.Cancelled: break
                case .failure(let e): self.showFailure(L("動画を書き出せませんでした"), e)
                }
            }
        }
    }
}

/// iPad で書き出せる動画の形式（ProRes と PNG の連番は Mac だけ）
extension MovieFormat {
    static let padFormats: [MovieFormat] = [.mp4, .gif, .apng]

    var contentType: UTType {
        switch self {
        case .mp4: return .mpeg4Movie
        case .prores: return .quickTimeMovie
        case .gif: return .gif
        case .apng, .pngSequence: return .png
        }
    }
}

struct PadMovieExportSheet: View {
    let progress: PadMovieProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("動画を書き出しています").font(.headline)
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
            HStack {
                Text("\(progress.done) / \(progress.total) コマ").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("キャンセル") { progress.cancel() }
            }
        }
        .padding(24)
        .frame(width: 360)
        .interactiveDismissDisabled()
    }
}

// MARK: - タイムラインの帯

/// キャンバスの下に出すタイムライン（パラパラ）。Mac の TimelineView を指で使える形にしたもの。
/// - 目盛りをなぞると再生位置が動く。マスをタップするとそのコマへ
/// - キーをドラッグすると動かす。空いた所をドラッグすると、帯を送る
/// - マスを長押しすると、そのコマに出すセル（スイッチの行）やキーの操作を選べる
struct PadTimelineView: View {
    let state: PadState
    @Bindable var editor: Editor

    private enum GridDrag {
        case scrub
        case pan(startX: CGFloat, startY: CGFloat)
        case moving(ref: TimelineKeyRef, offset: Int)
    }

    /// 長押しで開くメニューの対象（行・コマ）
    private struct MenuCell: Identifiable, Equatable {
        let track: UInt32
        let frame: Int
        var id: String { "\(track)-\(frame)" }
    }

    @State private var scrollX: CGFloat = 0
    @State private var scrollY: CGFloat = 0
    @State private var gridSize: CGSize = .zero
    @State private var drag: GridDrag?
    @State private var dragStart: CGPoint?
    @State private var longPress: Task<Void, Never>?
    @State private var menuCell: MenuCell?
    @State private var showsOnionSettings = false
    @State private var cell: CGFloat = 26

    private let rulerHeight: CGFloat = 26
    private let rowHeight: CGFloat = 38
    private let nameWidth: CGFloat = 130
    /// 行がこれより多ければ、縦にも送る
    private let maxVisibleRows = 4

    var body: some View {
        let t = editor.timeline
        VStack(spacing: 0) {
            Divider()
            header(t)
            Divider()
            HStack(spacing: 0) {
                names(t)
                    .frame(width: nameWidth)
                Divider()
                grid(t)
            }
            .frame(height: rulerHeight + CGFloat(min(max(t.tracks.count, 1), maxVisibleRows)) * rowHeight)
            if t.tracks.isEmpty {
                Text("「＋ セル」で今のコマに新しいセルを作って描きます。ほかのレイヤーの表示を切り替えるには、レイヤーを長押しして「タイムラインに足す」。")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .background(.bar)
        .onChange(of: editor.currentFrame) { _, f in reveal(frame: f) }
    }

    // MARK: 上段

    private func header(_ t: Timeline) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                iconButton(state.isPlaying ? "stop.fill" : "play.fill", state.isPlaying ? L("停止") : L("再生")) { state.togglePlayback() }
                iconButton("backward.end.fill", L("最初のコマへ")) { state.stopPlayback(); editor.goToFrame(0) }
                iconButton("chevron.left", L("前のコマ")) { state.stepFrame(-1) }
                iconButton("chevron.right", L("次のコマ")) { state.stepFrame(1) }
                Text("\(editor.currentFrame + 1) / \(t.frameCount)")
                    .font(.callout.monospacedDigit())
                    .frame(width: 76)
                Divider().frame(height: 22).padding(.horizontal, 4)
                Stepper(value: Binding(get: { t.fps }, set: { editor.setTimeline(fps: $0); restartIfPlaying() }), in: 1...60) {
                    Text("\(t.fps) fps").font(.callout.monospacedDigit())
                }
                .fixedSize()
                Stepper(value: Binding(get: { t.frameCount }, set: { editor.setTimeline(frameCount: $0) }), in: 1...10_000) {
                    Text("\(t.frameCount) コマ").font(.callout.monospacedDigit())
                }
                .fixedSize()
                .padding(.leading, 8)
                Toggle(isOn: Binding(get: { t.loop }, set: { editor.setTimeline(loop: $0) })) {
                    Label("ループ", systemImage: "repeat")
                }
                .toggleStyle(.button)
                .padding(.leading, 8)
                Divider().frame(height: 22).padding(.horizontal, 4)
                Toggle(isOn: $editor.onionSkin.enabled) {
                    Label("オニオンスキン", systemImage: "square.stack.3d.down.right")
                }
                .toggleStyle(.button)
                iconButton("slider.horizontal.3", L("前後に何コマ出すか")) { showsOnionSettings.toggle() }
                    .popover(isPresented: $showsOnionSettings) {
                        VStack(alignment: .leading, spacing: 12) {
                            Stepper(value: $editor.onionSkin.before, in: 0...5) {
                                Text("前 \(editor.onionSkin.before) コマ").monospacedDigit()
                            }
                            Stepper(value: $editor.onionSkin.after, in: 0...5) {
                                Text("後ろ \(editor.onionSkin.after) コマ").monospacedDigit()
                            }
                            Text("前のコマを赤、後ろのコマを青で薄く重ねる").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .frame(width: 260)
                    }
                Divider().frame(height: 22).padding(.horizontal, 4)
                iconButton("minus.magnifyingglass", L("タイムラインを縮める")) { cell = max(14, cell / 1.25) }
                iconButton("plus.magnifyingglass", L("タイムラインを広げる")) { cell = min(56, cell * 1.25) }
                Divider().frame(height: 22).padding(.horizontal, 4)
                Button {
                    state.stopPlayback()
                    editor.addCel()
                } label: {
                    Label("セル", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(editor.activeLayerID == nil)
                .accessibilityHint("今のコマに新しいセルを作って描く")
                iconButton("xmark", L("タイムラインを閉じる")) { state.setShowsTimeline(false) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 38, height: 38)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }

    private func restartIfPlaying() {
        if state.isPlaying { state.startPlayback() }
    }

    // MARK: 行の名前

    private func names(_ t: Timeline) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: rulerHeight)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(t.tracks, id: \.layer) { track in trackName(track) }
            }
            .offset(y: -scrollY)
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
        }
    }

    private func trackName(_ track: TimelineTrack) -> some View {
        let node = editor.doc.node(psdID: track.layer)
        return HStack(spacing: 6) {
            Image(systemName: node?.isSwitch == true ? "switch.2" : node?.isFolder == true ? "folder" : "photo")
                .font(.caption).foregroundStyle(.secondary).frame(width: 18)
            Text(node?.name ?? L("（削除されたレイヤー）")).font(.callout).lineLimit(1)
                .foregroundStyle(node == nil ? .secondary : .primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture {
            // 行の名前をタップすると、そのレイヤー（スイッチなら今出ているセル）を描く対象にする
            guard let node else { return }
            let target = node.isSwitch ? (node.children.first(where: \.visible) ?? node) : node
            editor.setActiveLayer(target.id)
        }
        .contextMenu {
            Button(role: .destructive) { editor.removeTrack(layer: track.layer) } label: {
                Label("タイムラインから外す", systemImage: "minus.circle")
            }
        }
    }

    // MARK: マス

    private func grid(_ t: Timeline) -> some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                drawGrid(ctx, size, t)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gridChanged($0, t) }.onEnded { gridEnded($0, t) })
            .onAppear { gridSize = geo.size }
            .onChange(of: geo.size) { _, s in gridSize = s; clampScroll() }
            .popover(item: $menuCell, attachmentAnchor: .rect(.rect(menuRect(geo.size)))) { m in
                cellMenu(m)
            }
        }
        .clipped()
    }

    /// 長押しのメニューを付ける場所（そのマス）
    private func menuRect(_ size: CGSize) -> CGRect {
        guard let m = menuCell, let row = editor.timeline.tracks.firstIndex(where: { $0.layer == m.track }) else { return .zero }
        return CGRect(x: CGFloat(m.frame) * cell - scrollX, y: rulerHeight + CGFloat(row) * rowHeight - scrollY, width: cell, height: rowHeight)
    }

    private var contentHeight: CGFloat { CGFloat(editor.timeline.tracks.count) * rowHeight }
    private var maxScrollX: CGFloat { max(0, CGFloat(editor.timeline.frameCount) * cell - gridSize.width + cell) }
    private var maxScrollY: CGFloat { max(0, contentHeight - (gridSize.height - rulerHeight)) }

    private func clampScroll() {
        scrollX = min(max(scrollX, 0), maxScrollX)
        scrollY = min(max(scrollY, 0), maxScrollY)
    }

    /// 今のコマが見えるように送る（再生中・前後のコマへ動いたとき）
    private func reveal(frame f: Int) {
        guard gridSize.width > 0 else { return }
        let x = CGFloat(f) * cell
        if x < scrollX {
            scrollX = x
        } else if x + cell > scrollX + gridSize.width {
            scrollX = x + cell - gridSize.width
        }
        clampScroll()
    }

    private func frame(atX x: CGFloat) -> Int { max(0, Int((x + scrollX) / cell)) }
    private func row(atY y: CGFloat) -> Int? {
        guard y >= rulerHeight else { return nil }
        let r = Int((y - rulerHeight + scrollY) / rowHeight)
        return editor.timeline.tracks.indices.contains(r) ? r : nil
    }

    private func gridChanged(_ v: DragGesture.Value, _ t: Timeline) {
        if dragStart == nil {
            dragStart = v.startLocation
            if v.startLocation.y < rulerHeight {
                drag = .scrub
                state.stopPlayback()
            } else {
                // 動かさずに押し続けたら、そのマスのメニュー
                let loc = v.startLocation
                longPress = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled, drag == nil, let r = row(atY: loc.y) else { return }
                    let f = frame(atX: loc.x)
                    guard f < editor.timeline.frameCount else { return }
                    state.stopPlayback()
                    editor.goToFrame(f)
                    menuCell = MenuCell(track: editor.timeline.tracks[r].layer, frame: f)
                    dragStart = nil
                }
            }
        }
        guard let start = dragStart else { return }
        if drag == nil, hypot(v.location.x - start.x, v.location.y - start.y) > 8 {
            longPress?.cancel()
            if let r = row(atY: start.y), t.tracks[r].keys.contains(where: { $0.frame == frame(atX: start.x) }) {
                drag = .moving(ref: .layer(t.tracks[r].layer, frame: frame(atX: start.x)), offset: 0)
            } else {
                drag = .pan(startX: scrollX, startY: scrollY)
            }
        }
        switch drag {
        case .scrub:
            editor.goToFrame(frame(atX: v.location.x))
        case let .pan(sx, sy):
            scrollX = sx - v.translation.width
            scrollY = sy - v.translation.height
            clampScroll()
        case let .moving(ref, _):
            drag = .moving(ref: ref, offset: Int((v.translation.width / cell).rounded()))
        case nil:
            break
        }
    }

    private func gridEnded(_ v: DragGesture.Value, _ t: Timeline) {
        longPress?.cancel()
        longPress = nil
        defer { drag = nil; dragStart = nil }
        guard dragStart != nil else { return } // 長押しでメニューを出した
        switch drag {
        case let .moving(ref, offset):
            if offset != 0 {
                state.stopPlayback()
                _ = editor.moveKeys([ref], by: offset)
                editor.goToFrame(ref.frame + offset)
            }
        case nil:
            // タップ: そのコマへ
            let f = frame(atX: v.startLocation.x)
            if f < t.frameCount {
                state.stopPlayback()
                editor.goToFrame(f)
            }
        default:
            break
        }
    }

    // MARK: 描く

    /// キーから次のキーまでの区間。最初のキーより前は、最初のキーの状態が続く（lead）
    private func spans(_ track: TimelineTrack, _ count: Int) -> [(start: Int, end: Int, key: TimelineKey, lead: Bool)] {
        let keys = track.keys.filter { $0.frame < count }
        var out: [(Int, Int, TimelineKey, Bool)] = []
        if let first = keys.first, first.frame > 0 { out.append((0, first.frame, first, true)) }
        for (i, k) in keys.enumerated() {
            out.append((k.frame, i + 1 < keys.count ? keys[i + 1].frame : count, k, false))
        }
        return out
    }

    private func drawGrid(_ ctx: GraphicsContext, _ size: CGSize, _ t: Timeline) {
        let accent = Color.accentColor
        let count = t.frameCount
        let f0 = max(0, Int(scrollX / cell)), f1 = min(count - 1, Int((scrollX + size.width) / cell))
        let current = editor.currentFrame
        let rowsTop = rulerHeight - scrollY
        let rowsBottom = rowsTop + CGFloat(t.tracks.count) * rowHeight
        let endX = CGFloat(count) * cell - scrollX

        // コマの区切り。5 コマごとに少し濃く、今のコマに色
        if f0 <= f1 {
            for f in f0...f1 {
                let x = CGFloat(f) * cell - scrollX
                let col = CGRect(x: x, y: rulerHeight, width: cell, height: max(rowsBottom, rulerHeight) - rulerHeight)
                if f == current {
                    ctx.fill(Path(col), with: .color(accent.opacity(0.18)))
                } else if (f + 1) % 5 == 0 {
                    ctx.fill(Path(col), with: .color(.primary.opacity(0.06)))
                }
                ctx.fill(Path(CGRect(x: x + cell - 1, y: rulerHeight, width: 1, height: col.height)), with: .color(.primary.opacity(0.1)))
            }
        }
        // コマの外（長さより後ろ）は薄く塞ぐ
        if endX < size.width {
            ctx.fill(Path(CGRect(x: max(endX, 0), y: 0, width: size.width - max(endX, 0), height: size.height)), with: .color(.primary.opacity(0.05)))
        }

        var c = ctx
        c.clip(to: Path(CGRect(x: 0, y: rulerHeight, width: size.width, height: size.height - rulerHeight)))
        for (i, track) in t.tracks.enumerated() {
            let y = rowsTop + CGFloat(i) * rowHeight
            guard y + rowHeight >= rulerHeight, y <= size.height else { continue }
            let node = editor.doc.node(psdID: track.layer)
            // 表示している間を帯で。スイッチならセルの名前を帯の中に書く
            for s in spans(track, count) where s.key.visible != false {
                let x = CGFloat(s.start) * cell - scrollX, w = CGFloat(s.end - s.start) * cell
                guard x + w >= 0, x <= size.width else { continue }
                c.fill(Path(CGRect(x: x, y: y + 1, width: w, height: rowHeight - 2)), with: .color(accent.opacity(s.lead ? 0.07 : 0.16)))
                if !s.lead, w - cell >= 14, let child = s.key.child,
                   let name = node?.children.first(where: { $0.psdID == child })?.name {
                    var cc = c
                    cc.clip(to: Path(CGRect(x: x + cell, y: y, width: w - cell - 2, height: rowHeight)))
                    cc.draw(Text(name).font(.caption).foregroundStyle(.secondary),
                            at: CGPoint(x: x + cell + 2, y: y + rowHeight / 2), anchor: .leading)
                }
            }
            // キー（動かしている間は行き先に）
            for k in track.keys where k.frame < count {
                var f = k.frame
                if case let .moving(ref, offset) = drag, ref == .layer(track.layer, frame: k.frame) { f += offset }
                let cx = CGFloat(f) * cell + cell / 2 - scrollX
                guard cx > -cell, cx < size.width + cell else { continue }
                let d: CGFloat = min(cell * 0.45, 12)
                var p = Path()
                p.move(to: CGPoint(x: cx, y: y + rowHeight / 2 - d / 2 - 1))
                p.addLine(to: CGPoint(x: cx + d / 2 + 1, y: y + rowHeight / 2))
                p.addLine(to: CGPoint(x: cx, y: y + rowHeight / 2 + d / 2 + 1))
                p.addLine(to: CGPoint(x: cx - d / 2 - 1, y: y + rowHeight / 2))
                p.closeSubpath()
                c.fill(p, with: .color(k.visible == false ? .secondary : accent))
            }
            c.fill(Path(CGRect(x: 0, y: y + rowHeight - 1, width: size.width, height: 1)), with: .color(.primary.opacity(0.12)))
        }

        // 目盛り
        ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: rulerHeight)), with: .color(Color(uiColor: .secondarySystemBackground)))
        let every = cell >= 22 ? 5 : cell >= 15 ? 10 : 20
        if f0 <= f1 {
            for f in f0...f1 {
                let x = CGFloat(f) * cell - scrollX
                if f == current {
                    ctx.fill(Path(CGRect(x: x, y: 0, width: cell, height: rulerHeight)), with: .color(accent.opacity(0.5)))
                }
                let h: CGFloat = (f + 1) % 5 == 0 ? 7 : 4
                ctx.fill(Path(CGRect(x: x + cell - 1, y: rulerHeight - h, width: 1, height: h)), with: .color(.primary.opacity(0.3)))
                if f == 0 || (f + 1) % every == 0 {
                    ctx.draw(Text("\(f + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: x + 3, y: rulerHeight / 2), anchor: .leading)
                }
            }
        }
        ctx.fill(Path(CGRect(x: 0, y: rulerHeight - 1, width: size.width, height: 1)), with: .color(.primary.opacity(0.15)))
    }

    // MARK: 長押しのメニュー

    @ViewBuilder
    private func cellMenu(_ m: MenuCell) -> some View {
        let track = editor.timeline.track(for: m.track)
        let node = editor.doc.node(psdID: m.track)
        let key = track?.keys.first { $0.frame == m.frame }
        VStack(alignment: .leading, spacing: 0) {
            Text("\(m.frame + 1) コマ目").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let node, node.isSwitch {
                        // セルを選んでこのコマに出す（上のセルから）
                        ForEach(node.children.reversed(), id: \.id) { c in
                            menuButton(c.name, checked: key?.child == c.psdID && key?.visible != false) {
                                editor.setKey(layer: m.track, TimelineKey(frame: m.frame, child: c.psdID))
                            }
                        }
                        menuButton(L("なし（空のコマ）"), checked: key?.visible == false) {
                            editor.setKey(layer: m.track, TimelineKey(frame: m.frame, visible: false))
                        }
                    } else {
                        menuButton(L("ここにキーを打つ（今の表示）")) {
                            editor.setKeyFromCurrentState(layer: m.track, frame: m.frame)
                        }
                    }
                    if key != nil {
                        Divider()
                        menuButton(L("キーを削除"), destructive: true) { editor.deleteKey(layer: m.track, frame: m.frame) }
                    }
                }
            }
            .frame(maxHeight: 360)
        }
        .frame(width: 240)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func menuButton(_ title: String, checked: Bool = false, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            action()
            menuCell = nil
        } label: {
            HStack {
                Text(title).foregroundStyle(destructive ? Color.red : Color.primary)
                Spacer()
                if checked { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
